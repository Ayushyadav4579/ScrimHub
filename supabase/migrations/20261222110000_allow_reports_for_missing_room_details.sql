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
