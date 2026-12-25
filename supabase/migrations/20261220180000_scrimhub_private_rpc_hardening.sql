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
