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
    join public.scrim_room_secrets rs on rs.scrim_id = s.id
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
