alter table public.scrims
  add column if not exists room_rules jsonb not null default '{}'::jsonb;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'scrims_room_rules_object_check'
      and conrelid = 'public.scrims'::regclass
  ) then
    alter table public.scrims
      add constraint scrims_room_rules_object_check
      check (jsonb_typeof(room_rules) = 'object');
  end if;
end
$$;
