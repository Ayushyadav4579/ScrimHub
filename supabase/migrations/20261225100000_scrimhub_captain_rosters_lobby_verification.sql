-- Captain-submitted team rosters and private organiser verification.
-- Lobby screenshots are processed in the browser and are never uploaded or stored.

create unique index if not exists registrations_id_scrim_id_uidx
  on public.registrations(id, scrim_id);

create table if not exists public.registration_players (
  id uuid primary key default gen_random_uuid(),
  registration_id uuid not null,
  scrim_id uuid not null references public.scrims(id) on delete cascade,
  slot_no smallint not null check (slot_no between 1 and 4),
  in_game_name text not null check (char_length(btrim(in_game_name)) between 2 and 40),
  player_uid text not null check (player_uid ~ '^[0-9]{5,15}$'),
  verification_status text not null default 'pending'
    check (verification_status in ('pending','matched','mismatch','missing')),
  verified_by uuid references auth.users(id) on delete set null,
  verified_at timestamptz,
  verification_note text check (verification_note is null or char_length(verification_note) <= 200),
  created_at timestamptz not null default now(),
  constraint registration_players_registration_scrim_fk
    foreign key (registration_id, scrim_id)
    references public.registrations(id, scrim_id) on delete cascade,
  constraint registration_players_slot_unique unique (registration_id, slot_no),
  constraint registration_players_uid_unique unique (scrim_id, player_uid)
);

create index if not exists registration_players_registration_idx
  on public.registration_players(registration_id, slot_no);
create index if not exists registration_players_scrim_idx
  on public.registration_players(scrim_id, verification_status);

alter table public.registration_players enable row level security;

revoke all on public.registration_players from anon, authenticated;
grant select on public.registration_players to authenticated;
grant update (verification_status, verified_by, verified_at, verification_note)
  on public.registration_players to authenticated;

drop policy if exists "Captains and hosts read registration rosters" on public.registration_players;
create policy "Captains and hosts read registration rosters"
on public.registration_players for select to authenticated
using (
  exists (
    select 1 from public.registrations r
    where r.id = registration_players.registration_id
      and r.user_id = (select auth.uid())
  )
  or exists (
    select 1
    from public.scrims s
    join public.profiles p on p.id = (select auth.uid())
    where s.id = registration_players.scrim_id
      and s.created_by = (select auth.uid())
      and p.organizer_approved = true
  )
);

drop policy if exists "Approved hosts verify roster players" on public.registration_players;
create policy "Approved hosts verify roster players"
on public.registration_players for update to authenticated
using (
  exists (
    select 1
    from public.scrims s
    join public.profiles p on p.id = (select auth.uid())
    where s.id = registration_players.scrim_id
      and s.created_by = (select auth.uid())
      and p.organizer_approved = true
  )
)
with check (
  verification_status in ('pending','matched','mismatch','missing')
  and (verified_by is null or verified_by = (select auth.uid()))
  and exists (
    select 1
    from public.scrims s
    join public.profiles p on p.id = (select auth.uid())
    where s.id = registration_players.scrim_id
      and s.created_by = (select auth.uid())
      and p.organizer_approved = true
  )
);

drop policy if exists "Players join open scrims" on public.registrations;
revoke insert on public.registrations from anon, authenticated;

create or replace function public.register_scrim_roster(
  p_scrim_id uuid,
  p_team_name text,
  p_players jsonb
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid := auth.uid();
  v_scrim public.scrims%rowtype;
  v_expected integer;
  v_count integer;
  v_registration_id uuid;
  v_player jsonb;
  v_slot integer := 0;
  v_name text;
  v_uid text;
begin
  if v_user_id is null then
    raise exception 'Sign in before registering.';
  end if;
  if p_players is null or jsonb_typeof(p_players) <> 'array' then
    raise exception 'Submit the complete player roster.';
  end if;
  if char_length(btrim(coalesce(p_team_name,''))) not between 2 and 40 then
    raise exception 'Team or entry name must be 2 to 40 characters.';
  end if;

  select * into v_scrim from public.scrims where id = p_scrim_id for update;
  if not found or v_scrim.status <> 'open'
     or v_scrim.starts_at <= now()
     or v_scrim.check_in_closes_at <= now() then
    raise exception 'This scrim is no longer accepting registrations.';
  end if;

  v_expected := case v_scrim.mode
    when 'BR Solo' then 1 when 'BR Duo' then 2
    when 'BR Squad' then 4 when 'Clash Squad' then 4 else 0
  end;
  v_count := jsonb_array_length(p_players);
  if v_expected = 0 or v_count <> v_expected then
    raise exception 'This mode requires exactly % registered player(s).', v_expected;
  end if;

  if exists (
    select 1 from jsonb_array_elements(p_players) as p(value)
    where coalesce(btrim(p.value->>'in_game_name'),'') !~ '^.{2,40}$'
       or coalesce(btrim(p.value->>'player_uid'),'') !~ '^[0-9]{5,15}$'
  ) then
    raise exception 'Every player needs a valid in-game name and a 5 to 15 digit UID.';
  end if;
  if (
    select count(distinct btrim(p.value->>'player_uid'))
    from jsonb_array_elements(p_players) as p(value)
  ) <> v_expected then
    raise exception 'A UID cannot appear more than once in the same roster.';
  end if;
  if exists (select 1 from public.registrations where scrim_id=p_scrim_id and user_id=v_user_id) then
    raise exception 'You have already registered for this scrim.';
  end if;

  v_player := p_players->0;
  insert into public.registrations (
    scrim_id,user_id,team_name,in_game_name,player_uid,status
  ) values (
    p_scrim_id,v_user_id,btrim(p_team_name),
    btrim(v_player->>'in_game_name'),btrim(v_player->>'player_uid'),'pending'
  ) returning id into v_registration_id;

  for v_player in select value from jsonb_array_elements(p_players)
  loop
    v_slot := v_slot + 1;
    v_name := btrim(v_player->>'in_game_name');
    v_uid := btrim(v_player->>'player_uid');
    insert into public.registration_players (
      registration_id,scrim_id,slot_no,in_game_name,player_uid
    ) values (v_registration_id,p_scrim_id,v_slot,v_name,v_uid);
  end loop;
  return v_registration_id;
end;
$$;

revoke all on function public.register_scrim_roster(uuid,text,jsonb) from public, anon;
grant execute on function public.register_scrim_roster(uuid,text,jsonb) to authenticated;
