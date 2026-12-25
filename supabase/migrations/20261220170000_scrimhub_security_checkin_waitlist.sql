-- ScrimHub security, mandatory check-in, no-show release and waitlist
-- This migration is additive to the live schema. It does not change Supabase Auth users or passwords.
create extension if not exists pg_cron;
create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

alter table public.scrims
  add column if not exists check_in_opens_at timestamptz,
  add column if not exists check_in_closes_at timestamptz;

alter table public.registrations
  add column if not exists checked_in_at timestamptz,
  add column if not exists waitlist_position integer;

do $$
declare c record;
begin
  for c in
    select conname
    from pg_constraint
    where conrelid = 'public.registrations'::regclass
      and contype = 'c'
      and pg_get_constraintdef(oid) ilike '%status%'
  loop
    execute format('alter table public.registrations drop constraint %I', c.conname);
  end loop;
end $$;

alter table public.registrations
  add constraint registrations_status_check
  check (status in ('pending','checked_in','confirmed','waitlisted','no_show','rejected','cancelled'));

create index if not exists registrations_checkin_order_idx
  on public.registrations(scrim_id, status, checked_in_at, created_at);

create or replace function public.set_scrim_checkin_window()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if new.check_in_opens_at is null then
    new.check_in_opens_at := new.starts_at - interval '60 minutes';
  end if;
  if new.check_in_closes_at is null then
    new.check_in_closes_at := new.starts_at - interval '15 minutes';
  end if;
  if new.check_in_opens_at >= new.check_in_closes_at
     or new.check_in_closes_at >= new.starts_at then
    raise exception 'Check-in must open before it closes, and close before the scrim starts.';
  end if;
  return new;
end;
$$;

drop trigger if exists set_scrim_checkin_window on public.scrims;
create trigger set_scrim_checkin_window
before insert or update of starts_at, check_in_opens_at, check_in_closes_at
on public.scrims
for each row execute function public.set_scrim_checkin_window();

update public.scrims
set check_in_opens_at = starts_at - interval '60 minutes',
    check_in_closes_at = starts_at - interval '15 minutes'
where check_in_opens_at is null or check_in_closes_at is null;

create or replace function private.finalize_scrim_checkin_internal(p_scrim_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_scrim public.scrims%rowtype;
  v_confirmed integer;
begin
  select * into v_scrim
  from public.scrims
  where id = p_scrim_id
  for update;

  if not found or now() < v_scrim.check_in_closes_at then
    return;
  end if;

  update public.registrations
  set status = 'no_show',
      waitlist_position = null
  where scrim_id = p_scrim_id
    and status = 'pending';

  with ranked as (
    select id,
           row_number() over (order by checked_in_at asc, created_at asc, id asc) as position
    from public.registrations
    where scrim_id = p_scrim_id
      and status = 'checked_in'
  )
  update public.registrations r
  set status = case when ranked.position <= v_scrim.team_slots then 'confirmed' else 'waitlisted' end,
      waitlist_position = case when ranked.position > v_scrim.team_slots then (ranked.position - v_scrim.team_slots)::integer else null end
  from ranked
  where r.id = ranked.id;

  select count(*) into v_confirmed
  from public.registrations
  where scrim_id = p_scrim_id and status = 'confirmed';

  if v_scrim.status in ('open','full') then
    update public.scrims
    set status = case when v_confirmed >= v_scrim.team_slots then 'full' else 'open' end,
        updated_at = now()
    where id = p_scrim_id;
  end if;
end;
$$;

create or replace function private.finalize_due_scrim_checkins()
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare v record;
begin
  for v in
    select id
    from public.scrims
    where check_in_closes_at <= now()
      and status in ('open','full')
  loop
    perform private.finalize_scrim_checkin_internal(v.id);
  end loop;
end;
$$;

create or replace function public.check_in_registration(p_registration_id uuid)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_reg public.registrations%rowtype;
  v_scrim public.scrims%rowtype;
  v_scrim_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Sign in to check in.';
  end if;

  select scrim_id into v_scrim_id
  from public.registrations
  where id = p_registration_id and user_id = auth.uid();

  if not found then
    raise exception 'Registration not found.';
  end if;

  -- Lock the scrim first so check-in and finalization use the same lock order.
  select * into v_scrim
  from public.scrims
  where id = v_scrim_id
  for update;

  if not found then
    raise exception 'Scrim not found.';
  end if;

  select * into v_reg
  from public.registrations
  where id = p_registration_id and user_id = auth.uid()
  for update;

  if not found then
    raise exception 'Registration not found.';
  end if;

  if v_scrim.status not in ('open','full') or now() < v_scrim.check_in_opens_at
     or now() >= v_scrim.check_in_closes_at or now() >= v_scrim.starts_at then
    raise exception 'Check-in is not open. Check the scrim schedule.';
  end if;

  if v_reg.status = 'checked_in' then
    return 'checked_in';
  end if;

  if v_reg.status <> 'pending' then
    raise exception 'This registration is no longer eligible for check-in.';
  end if;

  update public.registrations
  set status = 'checked_in',
      checked_in_at = now(),
      waitlist_position = null
  where id = p_registration_id;

  return 'checked_in';
end;
$$;

create or replace function public.finalize_scrim_checkin(p_scrim_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if auth.uid() is null then
    raise exception 'Sign in required.';
  end if;

  if not exists (
    select 1 from public.scrims s
    where s.id = p_scrim_id
      and (
        s.created_by = auth.uid()
        or exists (select 1 from public.registrations r where r.scrim_id = s.id and r.user_id = auth.uid())
        or exists (select 1 from public.moderator_allowlist m where m.user_id = auth.uid())
      )
  ) then
    raise exception 'You are not allowed to finalize this scrim.';
  end if;

  perform private.finalize_scrim_checkin_internal(p_scrim_id);
end;
$$;

create or replace function public.mark_registration_absent(p_registration_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_scrim_id uuid;
  v_scrim public.scrims%rowtype;
  v_next_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Sign in required.';
  end if;

  select s.* into v_scrim
  from public.scrims s
  join public.registrations r on r.scrim_id = s.id
  where r.id = p_registration_id
    and s.created_by = auth.uid()
    and exists (select 1 from public.profiles p where p.id = auth.uid() and p.organizer_approved = true)
  for update of s;

  if not found then
    raise exception 'Only the approved host can update this registration.';
  end if;

  v_scrim_id := v_scrim.id;

  update public.registrations
  set status = 'no_show', waitlist_position = null
  where id = p_registration_id and status = 'confirmed';

  if not found then
    raise exception 'Only a confirmed team can be marked absent.';
  end if;

  if now() < v_scrim.starts_at then
    select id into v_next_id
    from public.registrations
    where scrim_id = v_scrim_id and status = 'waitlisted'
    order by waitlist_position asc nulls last, created_at asc, id asc
    limit 1
    for update;

    if v_next_id is not null then
      update public.registrations
      set status = 'confirmed', waitlist_position = null
      where id = v_next_id;

      with ranked as (
        select id, row_number() over (order by waitlist_position asc nulls last, created_at asc, id asc) as position
        from public.registrations
        where scrim_id = v_scrim_id and status = 'waitlisted'
      )
      update public.registrations r
      set waitlist_position = ranked.position::integer
      from ranked
      where r.id = ranked.id;
    end if;
  end if;
end;
$$;

revoke all on function public.check_in_registration(uuid) from public, anon;
revoke all on function public.finalize_scrim_checkin(uuid) from public, anon;
revoke all on function public.mark_registration_absent(uuid) from public, anon;
grant execute on function public.check_in_registration(uuid) to authenticated;
grant execute on function public.finalize_scrim_checkin(uuid) to authenticated;
grant execute on function public.mark_registration_absent(uuid) to authenticated;
revoke all on function private.finalize_scrim_checkin_internal(uuid) from public, anon, authenticated;
revoke all on function private.finalize_due_scrim_checkins() from public, anon, authenticated;

-- Profile rows are private by default; moderators may read profiles to review requests.
drop policy if exists "Profiles are readable" on public.profiles;
create policy "Users read own profile and moderators read profiles"
on public.profiles for select to authenticated
using (
  id = (select auth.uid())
  or exists (select 1 from public.moderator_allowlist m where m.user_id = (select auth.uid()))
);

-- Preserve already-confirmed upcoming teams, but reconcile any legacy over-capacity scrims.
with legacy_confirmed as (
  select r.id, r.scrim_id, s.team_slots,
         row_number() over (partition by r.scrim_id order by r.created_at asc, r.id asc) as position
  from public.registrations r
  join public.scrims s on s.id = r.scrim_id
  where s.starts_at > now() and r.status = 'confirmed'
)
update public.registrations r
set status = case when legacy_confirmed.position <= legacy_confirmed.team_slots then 'confirmed' else 'waitlisted' end,
    checked_in_at = coalesce(r.checked_in_at, r.created_at),
    waitlist_position = case when legacy_confirmed.position > legacy_confirmed.team_slots then (legacy_confirmed.position - legacy_confirmed.team_slots)::integer else null end
from legacy_confirmed
where r.id = legacy_confirmed.id;

update public.scrims s
set status = case
  when (select count(*) from public.registrations r where r.scrim_id = s.id and r.status = 'confirmed') >= s.team_slots then 'full'
  else 'open'
end,
updated_at = now()
where s.starts_at > now() and s.status in ('open','full');

-- Registration is an application to participate. Confirmed capacity is allocated only after check-in closes.
drop policy if exists "Players cancel own registration" on public.registrations;
drop policy if exists "Players and hosts update registrations" on public.registrations;
drop policy if exists "Players join open scrims" on public.registrations;
create policy "Players join open scrims"
on public.registrations for insert to authenticated
with check (
  user_id = (select auth.uid())
  and status = 'pending'
  and exists (
    select 1 from public.scrims s
    where s.id = scrim_id and s.status = 'open' and s.starts_at > now() and s.check_in_closes_at > now()
  )
);

create policy "Players cancel own pending registrations"
on public.registrations for update to authenticated
using (user_id = (select auth.uid()) and status = 'pending')
with check (user_id = (select auth.uid()) and status = 'cancelled');

create policy "Approved hosts reject registrations"
on public.registrations for update to authenticated
using (
  exists (
    select 1 from public.scrims s
    join public.profiles p on p.id = (select auth.uid())
    where s.id = scrim_id and s.created_by = (select auth.uid()) and p.organizer_approved = true
  )
  and status in ('pending','checked_in','waitlisted')
)
with check (
  status = 'rejected'
  and exists (
    select 1 from public.scrims s
    join public.profiles p on p.id = (select auth.uid())
    where s.id = scrim_id and s.created_by = (select auth.uid()) and p.organizer_approved = true
  )
);

-- Organizer privileges must still be active for every scrim edit.
drop policy if exists "Organizers update own scrims" on public.scrims;
create policy "Approved organizers update own scrims"
on public.scrims for update to authenticated
using (
  created_by = (select auth.uid())
  and exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.organizer_approved = true)
)
with check (
  created_by = (select auth.uid())
  and exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.organizer_approved = true)
);

-- Revoked organizers lose all host access to private room details.
drop policy if exists "Host or confirmed players read room details" on public.scrim_room_secrets;
drop policy if exists "Host manages room details" on public.scrim_room_secrets;
drop policy if exists "Hosts delete room details" on public.scrim_room_secrets;
drop policy if exists "Hosts insert room details" on public.scrim_room_secrets;
drop policy if exists "Hosts update room details" on public.scrim_room_secrets;

create policy "Approved hosts read own room details"
on public.scrim_room_secrets for select to authenticated
using (
  exists (
    select 1 from public.scrims s
    join public.profiles p on p.id = (select auth.uid())
    where s.id = scrim_id and s.created_by = (select auth.uid()) and p.organizer_approved = true
  )
);

create policy "Confirmed players read released room details"
on public.scrim_room_secrets for select to authenticated
using (
  exists (
    select 1
    from public.registrations r
    join public.scrims s on s.id = r.scrim_id
    where r.scrim_id = scrim_room_secrets.scrim_id
      and r.user_id = (select auth.uid())
      and r.status = 'confirmed'
      and s.room_release_at is not null
      and now() >= s.room_release_at
  )
);

create policy "Approved hosts insert room details"
on public.scrim_room_secrets for insert to authenticated
with check (
  exists (
    select 1 from public.scrims s
    join public.profiles p on p.id = (select auth.uid())
    where s.id = scrim_id and s.created_by = (select auth.uid()) and p.organizer_approved = true
  )
);

create policy "Approved hosts update room details"
on public.scrim_room_secrets for update to authenticated
using (
  exists (
    select 1 from public.scrims s
    join public.profiles p on p.id = (select auth.uid())
    where s.id = scrim_id and s.created_by = (select auth.uid()) and p.organizer_approved = true
  )
)
with check (
  exists (
    select 1 from public.scrims s
    join public.profiles p on p.id = (select auth.uid())
    where s.id = scrim_id and s.created_by = (select auth.uid()) and p.organizer_approved = true
  )
);

create policy "Approved hosts delete room details"
on public.scrim_room_secrets for delete to authenticated
using (
  exists (
    select 1 from public.scrims s
    join public.profiles p on p.id = (select auth.uid())
    where s.id = scrim_id and s.created_by = (select auth.uid()) and p.organizer_approved = true
  )
);


-- Hosts may read registrations only while their organizer approval is active.
drop policy if exists "Players read own registrations" on public.registrations;
create policy "Players and approved hosts read registrations"
on public.registrations for select to authenticated
using (
  user_id = (select auth.uid())
  or exists (
    select 1 from public.scrims s
    join public.profiles p on p.id = (select auth.uid())
    where s.id = scrim_id and s.created_by = (select auth.uid()) and p.organizer_approved = true
  )
);

-- A revoked organizer cannot submit results or review reports as a moderator.
drop policy if exists "Hosts submit results" on public.match_results;
create policy "Approved hosts submit results"
on public.match_results for insert to authenticated
with check (
  submitted_by = (select auth.uid())
  and verified = false
  and exists (
    select 1 from public.scrims s
    join public.profiles p on p.id = (select auth.uid())
    where s.id = scrim_id and s.created_by = (select auth.uid()) and p.organizer_approved = true
  )
);

drop policy if exists "Reporters and moderators read reports" on public.reports;
create policy "Reporters and allowlisted moderators read reports"
on public.reports for select to authenticated
using (
  reporter_id = (select auth.uid())
  or exists (select 1 from public.moderator_allowlist m where m.user_id = (select auth.uid()))
);

-- Moderators receive setup status only; room IDs and passwords are never returned by this function.
create or replace function public.moderator_room_setup_alerts()
returns table (
  scrim_id uuid,
  title text,
  starts_at timestamptz,
  host_name text,
  room_ready boolean,
  room_release_at timestamptz
)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if auth.uid() is null or not exists (
    select 1 from public.moderator_allowlist m where m.user_id = auth.uid()
  ) then
    raise exception 'Moderator access required.';
  end if;

  return query
  select s.id, s.title, s.starts_at, p.display_name,
         (rs.scrim_id is not null and s.room_release_at is not null),
         s.room_release_at
  from public.scrims s
  join public.profiles p on p.id = s.created_by
  left join public.scrim_room_secrets rs on rs.scrim_id = s.id
  where s.status in ('open','full')
    and s.starts_at > now()
    and s.starts_at <= now() + interval '24 hours'
    and (rs.scrim_id is null or s.room_release_at is null)
  order by s.starts_at;
end;
$$;

revoke all on function public.moderator_room_setup_alerts() from public, anon;
grant execute on function public.moderator_room_setup_alerts() to authenticated;

-- Finalize overdue check-ins every minute. The scheduled function returns no player or room-secret data.
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'scrimhub_finalize_checkins';
    perform cron.schedule(
      'scrimhub_finalize_checkins',
      '* * * * *',
      'select private.finalize_due_scrim_checkins();'
    );
  end if;
end $$;
