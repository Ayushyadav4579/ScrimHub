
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
