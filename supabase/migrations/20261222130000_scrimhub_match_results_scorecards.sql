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
