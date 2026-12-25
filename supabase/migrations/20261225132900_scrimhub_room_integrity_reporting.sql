-- Add structured room-integrity reports and enforce the documented numeric room-ID format.
alter table public.match_feedback_reports
  drop constraint if exists match_feedback_reports_report_type_check;

alter table public.match_feedback_reports
  add constraint match_feedback_reports_report_type_check
  check (report_type = any (array[
    'result_correction'::text,
    'match_status'::text,
    'missing_room'::text,
    'fake_room'::text,
    'organizer_conduct'::text,
    'prize_dispute'::text,
    'other'::text
  ]));

alter table public.scrim_room_secrets
  add constraint scrim_room_secrets_room_id_format_check
  check (room_id ~ '^[0-9]{6,15}$');
