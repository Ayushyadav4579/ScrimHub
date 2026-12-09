# ScrimHub backend setup

The current deployed site is a static front-end. This repository now includes a Supabase schema to prepare for shared accounts and data.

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
- Registrations belong to the signed-in player; organizers can see registrations for their own scrims.
- Result rows are public only after verification.
- Reports are private to the reporter and moderators.
- Scrims are constrained to free entry. No betting, entry-fee or prize-wagering workflow is included.

## Important
This schema is a starting point, not a complete security audit. Review policies and test with separate anon/player/organizer accounts before collecting real users' data. Do not put the Supabase service-role key in browser code. Do not collect payment credentials, passwords, or unnecessary personal information from players.
