-- ScrimHub shared backend schema for Supabase
-- Run in Supabase SQL Editor after creating a project.
-- Free-entry community scrims only. No betting, entry-fee or prize-wagering tables.

create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default 'Player' check (char_length(display_name) between 1 and 40),
  username text unique check (username is null or username ~ '^[a-zA-Z0-9_]{3,20}$'),
  role text not null default 'player' check (role in ('player','organizer','moderator')),
  organizer_requested boolean not null default false,
  organizer_approved boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists public.scrims (
  id uuid primary key default gen_random_uuid(),
  created_by uuid not null references public.profiles(id) on delete restrict,
  title text not null check (char_length(title) between 3 and 60),
  mode text not null check (mode in ('BR Squad','Clash Squad','BR Duo','BR Solo')),
  map text not null check (char_length(map) between 2 and 30),
  starts_at timestamptz not null,
  team_slots integer not null check (team_slots between 2 and 48),
  status text not null default 'open' check (status in ('draft','open','full','closed','completed','cancelled')),
  free_entry boolean not null default true check (free_entry = true),
  room_rules jsonb not null default '{}'::jsonb check (jsonb_typeof(room_rules) = 'object'),
  room_release_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.registrations (
  id uuid primary key default gen_random_uuid(),
  scrim_id uuid not null references public.scrims(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  team_name text not null check (char_length(team_name) between 2 and 40),
  in_game_name text not null check (char_length(in_game_name) between 2 and 40),
  player_uid text check (player_uid is null or player_uid ~ '^[0-9]{5,15}$'),
  status text not null default 'confirmed' check (status in ('pending','confirmed','rejected','cancelled')),
  created_at timestamptz not null default now(),
  unique (scrim_id, user_id)
);

-- Keep room credentials separate so public scrim listings cannot expose them.
create table if not exists public.scrim_room_secrets (
  scrim_id uuid primary key references public.scrims(id) on delete cascade,
  room_id text not null check (char_length(room_id) between 1 and 40),
  room_password text not null check (char_length(room_password) between 1 and 80),
  updated_at timestamptz not null default now()
);

create table if not exists public.match_results (
  id uuid primary key default gen_random_uuid(),
  scrim_id uuid not null references public.scrims(id) on delete cascade,
  team_name text not null check (char_length(team_name) between 2 and 40),
  placement integer check (placement between 1 and 100),
  eliminations integer not null default 0 check (eliminations between 0 and 100),
  points integer not null default 0 check (points between 0 and 1000),
  proof_url text,
  submitted_by uuid not null references public.profiles(id) on delete restrict,
  verified boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists public.reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  scrim_id uuid references public.scrims(id) on delete set null,
  reported_user_id uuid references public.profiles(id) on delete set null,
  reason text not null check (char_length(reason) between 8 and 500),
  status text not null default 'open' check (status in ('open','reviewing','resolved','dismissed')),
  created_at timestamptz not null default now()
);

create index if not exists scrims_public_listing_idx on public.scrims(status, starts_at);
create index if not exists registrations_scrim_idx on public.registrations(scrim_id, status);
create index if not exists results_scrim_idx on public.match_results(scrim_id, verified);

-- Automatically create a player profile after Supabase Auth signup.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  insert into public.profiles (id, display_name)
  values (new.id, coalesce(nullif(new.raw_user_meta_data->>'display_name',''), 'Player'))
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
after insert on auth.users
for each row execute procedure public.handle_new_user();

alter table public.profiles enable row level security;
alter table public.scrims enable row level security;
alter table public.registrations enable row level security;
alter table public.scrim_room_secrets enable row level security;
alter table public.match_results enable row level security;
alter table public.reports enable row level security;

-- Profiles: users can read public profile basics; users can update only their own row.
drop policy if exists "Profiles are readable" on public.profiles;
create policy "Profiles are readable" on public.profiles for select to authenticated using (true);
drop policy if exists "Users update own profile" on public.profiles;
create policy "Users update own profile" on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

-- Public can discover only listed scrims; only approved organizers can create/update their own.
drop policy if exists "Public reads listed scrims" on public.scrims;
create policy "Public reads listed scrims" on public.scrims for select to anon, authenticated using (status in ('open','full','closed','completed'));
drop policy if exists "Approved organizers create scrims" on public.scrims;
create policy "Approved organizers create scrims" on public.scrims for insert to authenticated
with check (created_by = auth.uid() and free_entry = true and exists (
  select 1 from public.profiles p where p.id = auth.uid() and p.organizer_approved = true
));
drop policy if exists "Organizers update own scrims" on public.scrims;
create policy "Organizers update own scrims" on public.scrims for update to authenticated
using (created_by = auth.uid() and exists (select 1 from public.profiles p where p.id = auth.uid() and p.organizer_approved = true))
with check (created_by = auth.uid() and free_entry = true);

-- A player may create and read their own registration. Organizers can view registrations for their own scrims.
drop policy if exists "Players read own registrations" on public.registrations;
create policy "Players read own registrations" on public.registrations for select to authenticated
using (user_id = auth.uid() or exists (select 1 from public.scrims s where s.id = scrim_id and s.created_by = auth.uid()));
drop policy if exists "Players join open scrims" on public.registrations;
create policy "Players join open scrims" on public.registrations for insert to authenticated
with check (user_id = auth.uid() and exists (select 1 from public.scrims s where s.id = scrim_id and s.status = 'open' and s.free_entry = true));
drop policy if exists "Players cancel own registration" on public.registrations;
create policy "Players cancel own registration" on public.registrations for update to authenticated
using (user_id = auth.uid()) with check (user_id = auth.uid() and status = 'cancelled');

-- Only the host or confirmed participants may read room details, and only after release time.
drop policy if exists "Host manages room details" on public.scrim_room_secrets;
create policy "Host manages room details" on public.scrim_room_secrets for all to authenticated
using (exists (select 1 from public.scrims s where s.id = scrim_id and s.created_by = auth.uid()))
with check (exists (select 1 from public.scrims s where s.id = scrim_id and s.created_by = auth.uid()));
drop policy if exists "Confirmed players read released room details" on public.scrim_room_secrets;
create policy "Confirmed players read released room details" on public.scrim_room_secrets for select to authenticated
using (
  exists (
    select 1 from public.registrations r
    join public.scrims s on s.id = r.scrim_id
    where r.scrim_id = scrim_room_secrets.scrim_id
      and r.user_id = auth.uid()
      and r.status = 'confirmed'
      and s.room_release_at is not null
      and now() >= s.room_release_at
  )
);

-- Results are visible after being verified; hosts may submit results for their own scrims.
drop policy if exists "Read verified results" on public.match_results;
create policy "Read verified results" on public.match_results for select to anon, authenticated using (verified = true or submitted_by = auth.uid());
drop policy if exists "Hosts submit results" on public.match_results;
create policy "Hosts submit results" on public.match_results for insert to authenticated
with check (submitted_by = auth.uid() and exists (select 1 from public.scrims s where s.id = scrim_id and s.created_by = auth.uid()));

-- Users may submit reports; only moderators can review them (moderator approval is admin-managed).
drop policy if exists "Users submit own reports" on public.reports;
create policy "Users submit own reports" on public.reports for insert to authenticated
with check (reporter_id = auth.uid());
drop policy if exists "Reporters and moderators read reports" on public.reports;
create policy "Reporters and moderators read reports" on public.reports for select to authenticated
using (reporter_id = auth.uid() or exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'moderator'));

-- Limit profile writes: users may edit display_name/username only, not role or approval flags.
revoke update on public.profiles from authenticated;
grant update (display_name, username, organizer_requested) on public.profiles to authenticated;
grant select on public.profiles, public.scrims, public.registrations, public.match_results, public.reports to authenticated;
grant select on public.scrims, public.match_results to anon;
grant insert on public.scrims, public.registrations, public.match_results, public.reports to authenticated;
grant update on public.scrims, public.registrations to authenticated;
grant select, insert, update, delete on public.scrim_room_secrets to authenticated;


-- Moderator access and organizer approval.
create table if not exists public.moderator_allowlist (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.moderator_allowlist enable row level security;
drop policy if exists "Users can read their own moderator status" on public.moderator_allowlist;
create policy "Users can read their own moderator status"
  on public.moderator_allowlist for select to authenticated
  using (user_id = (select auth.uid()));
revoke all on public.moderator_allowlist from anon, authenticated;
grant select on public.moderator_allowlist to authenticated;

create or replace function public.guard_profile_privilege_changes()
returns trigger language plpgsql set search_path = public, pg_temp as $$
begin
  if auth.uid() is not null
     and (new.role is distinct from old.role
       or new.organizer_approved is distinct from old.organizer_approved)
     and not exists (select 1 from public.moderator_allowlist m where m.user_id = auth.uid()) then
    raise exception 'Only authorized moderators can change account roles or organizer approval.';
  end if;
  return new;
end;
$$;
drop trigger if exists guard_profile_privilege_changes on public.profiles;
create trigger guard_profile_privilege_changes before update on public.profiles
for each row execute function public.guard_profile_privilege_changes();

drop policy if exists "Moderators review pending organizer requests" on public.profiles;
create policy "Moderators review pending organizer requests"
on public.profiles for update to authenticated
using (id <> (select auth.uid()) and organizer_requested = true
  and exists (select 1 from public.moderator_allowlist m where m.user_id = (select auth.uid())))
with check (id <> (select auth.uid()) and organizer_requested = false
  and role in ('player','organizer') and organizer_approved = (role = 'organizer'));
grant update (role, organizer_approved, organizer_requested) on public.profiles to authenticated;


-- Current security, mandatory check-in and waiting-list controls for fresh installations.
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


-- Keep privileged RPC implementations out of the exposed API schema.
-- Keep privileged database functions outside the exposed PostgREST schema.
grant usage on schema private to authenticated;

create or replace function private.check_in_registration_internal(p_registration_id uuid)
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

  if v_scrim.status not in ('open','full')
     or now() < v_scrim.check_in_opens_at
     or now() >= v_scrim.check_in_closes_at
     or now() >= v_scrim.starts_at then
    raise exception 'Check-in is not open. Check the scrim schedule.';
  end if;

  if v_reg.status = 'checked_in' then
    return 'checked_in';
  end if;

  if v_reg.status <> 'pending' then
    raise exception 'This registration is no longer eligible for check-in.';
  end if;

  update public.registrations
  set status = 'checked_in', checked_in_at = now(), waitlist_position = null
  where id = p_registration_id;

  return 'checked_in';
end;
$$;

create or replace function private.finalize_scrim_checkin_for_user(p_scrim_id uuid)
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

create or replace function private.mark_registration_absent_internal(p_registration_id uuid)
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

    if v_next_id is not null then      update public.registrations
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

create or replace function private.moderator_room_setup_alerts_internal()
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

-- Public API wrappers are SECURITY INVOKER; privileged work runs in the private schema.
create or replace function public.check_in_registration(p_registration_id uuid)
returns text
language sql
security invoker
set search_path = public, pg_temp
as $$
  select private.check_in_registration_internal(p_registration_id);
$$;

create or replace function public.finalize_scrim_checkin(p_scrim_id uuid)
returns void
language sql
security invoker
set search_path = public, pg_temp
as $$
  select private.finalize_scrim_checkin_for_user(p_scrim_id);
$$;

create or replace function public.mark_registration_absent(p_registration_id uuid)
returns void
language sql
security invoker
set search_path = public, pg_temp
as $$
  select private.mark_registration_absent_internal(p_registration_id);
$$;

create or replace function public.moderator_room_setup_alerts()
returns table (
  scrim_id uuid,
  title text,
  starts_at timestamptz,
  host_name text,
  room_ready boolean,
  room_release_at timestamptz
)
language sql
security invoker
set search_path = public, pg_temp
as $$
  select * from private.moderator_room_setup_alerts_internal();
$$;

revoke all on function public.check_in_registration(uuid) from public, anon;
revoke all on function public.finalize_scrim_checkin(uuid) from public, anon;
revoke all on function public.mark_registration_absent(uuid) from public, anon;
revoke all on function public.moderator_room_setup_alerts() from public, anon;
grant execute on function public.check_in_registration(uuid) to authenticated;
grant execute on function public.finalize_scrim_checkin(uuid) to authenticated;
grant execute on function public.mark_registration_absent(uuid) to authenticated;
grant execute on function public.moderator_room_setup_alerts() to authenticated;

revoke all on function private.check_in_registration_internal(uuid) from public, anon;
revoke all on function private.finalize_scrim_checkin_for_user(uuid) from public, anon;
revoke all on function private.mark_registration_absent_internal(uuid) from public, anon;
revoke all on function private.moderator_room_setup_alerts_internal() from public, anon;
grant execute on function private.check_in_registration_internal(uuid) to authenticated;
grant execute on function private.finalize_scrim_checkin_for_user(uuid) to authenticated;
grant execute on function private.mark_registration_absent_internal(uuid) to authenticated;
grant execute on function private.moderator_room_setup_alerts_internal() to authenticated;

-- Room issue reports and participant/host/moderator access.
create table if not exists public.room_issue_reports (
  id uuid primary key default gen_random_uuid(),
  scrim_id uuid not null references public.scrims(id) on delete cascade,
  reporter_id uuid not null references auth.users(id) on delete cascade,
  issue_type text not null check (issue_type in ('room_not_found','wrong_password','details_missing','other')),
  message text not null default '' check (char_length(message) <= 500),
  status text not null default 'open' check (status in ('open','resolved')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists room_issue_reports_scrim_status_idx
  on public.room_issue_reports(scrim_id, status, created_at desc);

alter table public.room_issue_reports enable row level security;

drop policy if exists room_issue_reports_insert_eligible_player on public.room_issue_reports;
create policy room_issue_reports_insert_eligible_player
on public.room_issue_reports for insert to authenticated
with check (
  reporter_id = auth.uid()
  and exists (
    select 1
    from public.registrations r
    join public.scrims s on s.id = r.scrim_id
    where r.scrim_id = room_issue_reports.scrim_id
      and r.user_id = auth.uid()
      and r.status = 'confirmed'
      and s.room_release_at is not null
      and s.room_release_at <= now()
  )
);

drop policy if exists room_issue_reports_select_participants_hosts_mods on public.room_issue_reports;
create policy room_issue_reports_select_participants_hosts_mods
on public.room_issue_reports for select to authenticated
using (
  reporter_id = auth.uid()
  or exists (
    select 1 from public.scrims s
    where s.id = room_issue_reports.scrim_id
      and s.created_by = auth.uid()
      and exists (select 1 from public.profiles p where p.id = auth.uid() and p.organizer_approved = true)
  )
  or exists (select 1 from public.moderator_allowlist m where m.user_id = auth.uid())
);

drop policy if exists room_issue_reports_update_hosts_mods on public.room_issue_reports;
create policy room_issue_reports_update_hosts_mods
on public.room_issue_reports for update to authenticated
using (
  exists (
    select 1 from public.scrims s
    where s.id = room_issue_reports.scrim_id
      and (
        (s.created_by = auth.uid() and exists (select 1 from public.profiles p where p.id = auth.uid() and p.organizer_approved = true))
        or exists (select 1 from public.moderator_allowlist m where m.user_id = auth.uid())
      )
  )
)
with check (
  status in ('open','resolved')
  and exists (
    select 1 from public.scrims s
    where s.id = room_issue_reports.scrim_id
      and (
        (s.created_by = auth.uid() and exists (select 1 from public.profiles p where p.id = auth.uid() and p.organizer_approved = true))
        or exists (select 1 from public.moderator_allowlist m where m.user_id = auth.uid())
      )
  )
);

grant select, insert, update on public.room_issue_reports to authenticated;
revoke all on public.room_issue_reports from anon, public;

-- Match results and shareable scorecards (also tracked as a versioned migration).
-- ScrimHub match results and shareable points tables.
create table if not exists public.scrim_result_matches (
  id uuid primary key default gen_random_uuid(),
  scrim_id uuid not null references public.scrims(id) on delete cascade,
  match_number integer not null default 1 check (match_number between 1 and 20),
  kill_point_value numeric(6,2) not null default 1 check (kill_point_value between 0 and 100),
  placement_points jsonb not null default '{"1":12,"2":9,"3":8,"4":7,"5":6,"6":5,"7":4,"8":3,"9":2,"10":1,"11":0,"12":0}'::jsonb,
  published boolean not null default false,
  submitted_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (scrim_id, match_number)
);

create table if not exists public.scrim_result_entries (
  id uuid primary key default gen_random_uuid(),
  match_id uuid not null references public.scrim_result_matches(id) on delete cascade,
  registration_id uuid not null references public.registrations(id) on delete restrict,
  team_name text not null,
  placement integer not null check (placement between 1 and 48),
  kills integer not null default 0 check (kills between 0 and 100),
  placement_points numeric(8,2) not null default 0,
  kill_points numeric(8,2) not null default 0,
  total_points numeric(8,2) not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (match_id, registration_id),
  unique (match_id, placement)
);

create index if not exists scrim_result_matches_public_idx
  on public.scrim_result_matches(published, scrim_id, match_number);
create index if not exists scrim_result_entries_match_rank_idx
  on public.scrim_result_entries(match_id, total_points desc, placement asc);

alter table public.scrim_result_matches enable row level security;
alter table public.scrim_result_entries enable row level security;

create or replace function public.calculate_scrim_result_entry()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_scrim_id uuid;
  v_kill_rate numeric(6,2);
  v_placement_map jsonb;
  v_team_name text;
  v_status text;
begin
  select m.scrim_id, m.kill_point_value, m.placement_points
    into v_scrim_id, v_kill_rate, v_placement_map
  from public.scrim_result_matches m
  where m.id = new.match_id;

  if not found then raise exception 'Result match not found.'; end if;

  select r.team_name, r.status
    into v_team_name, v_status
  from public.registrations r
  where r.id = new.registration_id
    and r.scrim_id = v_scrim_id;

  if not found or v_status <> 'confirmed' then
    raise exception 'Only confirmed teams from this scrim can receive a result.';
  end if;

  new.team_name := v_team_name;
  new.placement_points := coalesce((v_placement_map ->> new.placement::text)::numeric, 0);
  new.kill_points := new.kills * v_kill_rate;
  new.total_points := new.placement_points + new.kill_points;
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists calculate_scrim_result_entry on public.scrim_result_entries;
create trigger calculate_scrim_result_entry
before insert or update of match_id, registration_id, placement, kills
on public.scrim_result_entries
for each row execute function public.calculate_scrim_result_entry();

create or replace function public.guard_scrim_result_publish()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare v_count integer;
begin
  if new.published and not old.published then
    select count(*) into v_count
    from public.scrim_result_entries e
    where e.match_id = new.id;
    if v_count < 2 then
      raise exception 'Add results for at least two teams before publishing.';
    end if;
  end if;
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists guard_scrim_result_publish on public.scrim_result_matches;
create trigger guard_scrim_result_publish
before update of published on public.scrim_result_matches
for each row execute function public.guard_scrim_result_publish();

drop policy if exists scrim_result_matches_select_published_or_host on public.scrim_result_matches;
create policy scrim_result_matches_select_published_or_host
on public.scrim_result_matches for select to anon, authenticated
using (
  published = true
  or exists (
    select 1 from public.scrims s
    join public.profiles p on p.id = auth.uid()
    where s.id = scrim_id and s.created_by = auth.uid() and p.organizer_approved = true
  )
);

drop policy if exists scrim_result_matches_insert_host on public.scrim_result_matches;
create policy scrim_result_matches_insert_host
on public.scrim_result_matches for insert to authenticated
with check (
  submitted_by = auth.uid()
  and published = false
  and exists (
    select 1 from public.scrims s
    join public.profiles p on p.id = auth.uid()
    where s.id = scrim_id and s.created_by = auth.uid() and p.organizer_approved = true
  )
);

drop policy if exists scrim_result_matches_update_host on public.scrim_result_matches;
create policy scrim_result_matches_update_host
on public.scrim_result_matches for update to authenticated
using (
  exists (
    select 1 from public.scrims s
    join public.profiles p on p.id = auth.uid()
    where s.id = scrim_id and s.created_by = auth.uid() and p.organizer_approved = true
  )
)
with check (
  submitted_by = auth.uid()
  and exists (
    select 1 from public.scrims s
    join public.profiles p on p.id = auth.uid()
    where s.id = scrim_id and s.created_by = auth.uid() and p.organizer_approved = true
  )
);

drop policy if exists scrim_result_entries_select_published_or_host on public.scrim_result_entries;
create policy scrim_result_entries_select_published_or_host
on public.scrim_result_entries for select to anon, authenticated
using (
  exists (
    select 1 from public.scrim_result_matches m
    where m.id = match_id
      and (
        m.published = true
        or exists (
          select 1 from public.scrims s
          join public.profiles p on p.id = auth.uid()
          where s.id = m.scrim_id and s.created_by = auth.uid() and p.organizer_approved = true
        )
      )
  )
);

drop policy if exists scrim_result_entries_insert_host on public.scrim_result_entries;
create policy scrim_result_entries_insert_host
on public.scrim_result_entries for insert to authenticated
with check (
  exists (
    select 1 from public.scrim_result_matches m
    join public.scrims s on s.id = m.scrim_id
    join public.profiles p on p.id = auth.uid()
    join public.registrations r on r.id = registration_id and r.scrim_id = s.id
    where m.id = match_id
      and m.published = false
      and s.created_by = auth.uid()
      and p.organizer_approved = true
      and r.status = 'confirmed'
  )
);

drop policy if exists scrim_result_entries_update_host on public.scrim_result_entries;
create policy scrim_result_entries_update_host
on public.scrim_result_entries for update to authenticated
using (
  exists (
    select 1 from public.scrim_result_matches m
    join public.scrims s on s.id = m.scrim_id
    join public.profiles p on p.id = auth.uid()
    where m.id = match_id and s.created_by = auth.uid() and p.organizer_approved = true
  )
)
with check (
  exists (
    select 1 from public.scrim_result_matches m
    join public.scrims s on s.id = m.scrim_id
    join public.profiles p on p.id = auth.uid()
    join public.registrations r on r.id = registration_id and r.scrim_id = s.id
    where m.id = match_id
      and m.published = false
      and s.created_by = auth.uid()
      and p.organizer_approved = true
      and r.status = 'confirmed'
  )
);

grant select on public.scrim_result_matches, public.scrim_result_entries to anon, authenticated;
drop policy if exists scrim_result_entries_delete_host_draft on public.scrim_result_entries;
create policy scrim_result_entries_delete_host_draft
on public.scrim_result_entries for delete to authenticated
using (
  exists (
    select 1 from public.scrim_result_matches m
    join public.scrims s on s.id = m.scrim_id
    join public.profiles p on p.id = auth.uid()
    where m.id = match_id and m.published = false
      and s.created_by = auth.uid() and p.organizer_approved = true
  )
);

grant insert, update on public.scrim_result_matches, public.scrim_result_entries to authenticated;
grant delete on public.scrim_result_entries to authenticated;
revoke all on function public.calculate_scrim_result_entry() from public, anon, authenticated;
revoke all on function public.guard_scrim_result_publish() from public, anon, authenticated;
