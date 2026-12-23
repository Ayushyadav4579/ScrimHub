# ScrimHub backend setup

ScrimHub uses Supabase Auth and a shared Postgres database. The frontend uses the database as its only source of truth; it does not show local demo scrims when the database is unavailable.

## Connect the backend
1. Create a Supabase project on its free tier (do not add billing/payment details).
2. In Supabase, open **SQL Editor → New query**.
3. Paste and run `supabase/schema.sql`.
4. In Project Settings → API, copy the Project URL and anon/public key. Never share the service-role key.
5. Connect the Supabase app integration in ChatGPT so the project schema and auth can be configured and verified.

## Security design in the schema
- Supabase Auth users get a player profile automatically.
- Organizer access requires explicit approval; new users cannot grant themselves organizer approval.
- Public users can see listed scrim details, but not room IDs/passwords.
- Room credentials are in a separate table and become readable only to the host or confirmed players after the release time.
- Registrations belong to the signed-in player; approved organizers can see registrations for their own scrims.
- Teams must check in from 60 minutes until 15 minutes before the match. Unchecked registrations are automatically released at the deadline; checked-in teams are allocated within capacity and the rest are waitlisted.
- Supabase Cron finalizes check-in deadlines every minute. Confirmed teams marked absent before match start release their slot to the next waiting team.
- Profiles are visible only to their owner and allowlisted moderators.
- Each scrim stores organiser-declared room rules in `scrims.room_rules` (JSONB); players can review them before registering and in My Registrations. These declarations do not change or verify Free Fire room settings.
- Result rows are public only after verification.
- Reports are private to the reporter and moderators.
- ScrimHub does not collect entry fees or payouts. Paid-entry and payout features are not enabled.

## Important
Leaked-password protection is an Auth Dashboard setting and is not configurable through this SQL schema. Supabase documents this feature as available on Pro plans and above; do not assume it is enabled on this project.

Leaked-password protection is an Auth Dashboard setting and is not configurable through this SQL schema. Supabase documents this feature as available on Pro plans and above; do not assume it is enabled on this project.

This schema is a starting point, not a complete security audit. Review policies and test with separate anon/player/organizer accounts before collecting real users' data. Do not put the Supabase service-role key in browser code. Do not collect payment credentials, passwords, or unnecessary personal information from players.
