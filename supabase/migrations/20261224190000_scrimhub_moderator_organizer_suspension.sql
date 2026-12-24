drop policy if exists moderators_suspend_approved_organizers on public.profiles;
create policy moderators_suspend_approved_organizers on public.profiles for update to authenticated
using (id <> (select auth.uid()) and role='organizer' and organizer_approved=true and exists(select 1 from public.moderator_allowlist m where m.user_id=(select auth.uid())))
with check (id <> (select auth.uid()) and role='player' and organizer_approved=false and organizer_requested=false and exists(select 1 from public.moderator_allowlist m where m.user_id=(select auth.uid())));