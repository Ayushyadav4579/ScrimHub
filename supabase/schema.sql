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
