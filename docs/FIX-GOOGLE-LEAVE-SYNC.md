# Google Calendar approved-leave sync fix

Based on the saved source archive dated 17 December 2026 (1). This is a targeted source fix, not a live deployment.

## Changes
- Wait for the sync attempt before returning from the Google OAuth callback, switch-on action and employee leave history. Previously these started unawaited work which could be interrupted by serverless request termination.
- Preserve the employee's explicit leave write permission request when reconnecting; show permission recovery controls when Google write access is missing.
- If the Google write grant cannot be persisted or its queue cannot be prepared, report the failure rather than saying leave sync is enabled.
- Show connection, permission and database setup problems in My Leave / My Profile. Permit retry of pending as well as failed jobs (pending jobs still respect database back-off).
- When Google rejects an apparently valid access token, refresh once and retry the event write.
- Omit optional source metadata when no URL exists and fix the midnight boundary for a half-day ending at 24:00.
- Keep the existing private, busy, per-working-day event and cancellation logic, employee authorization, duplicate prevention, timesheet suggestion filtering and daily retry sweep.

## Deploy
1. Back up the existing source and database.
2. In Supabase SQL Editor, verify that migration 0022 was already applied. Run this read-only query:
   ```sql
   select to_regclass('public.leave_calendar_events') as queue,
          to_regprocedure('public.leave_calendar_claim(integer,uuid)') as claim_function,
          to_regprocedure('public.calendar_leave_write_set(uuid,text,boolean,boolean)') as permission_function;
   ```
   If any value is null, check migration history and apply missing migrations in order. In particular, apply **0022_leave_calendar_sync.sql** if missing; do not rerun it if already applied. This patch requires no new database migration.
3. Google Cloud Console: ensure Google Calendar API is enabled, OAuth consent/data access includes the existing read-only scope and `https://www.googleapis.com/auth/calendar.events.owned`, and the employee is an authorized test user if the app is in Testing.
4. Verify Vercel Production environment variables: GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET, GOOGLE_REDIRECT_URI, INTEGRATION_TOKEN_ENCRYPTION_KEY, SUPABASE_SERVICE_ROLE_KEY (or SUPABASE_SECRET_KEY), and CRON_SECRET. Never share values in screenshots or logs. Redirect URI must match Google exactly.
5. Merge the changes into your current Git repository (do not overwrite any newer work), run `npm ci`, `npm run typecheck`, `npm test`, and `npm run build` locally, then deploy the updated commit via Vercel.

## Real test (two separate accounts)
1. Sign into the app as an employee. My Profile > Connected accounts > Google Calendar. Connect the employee's own Google account if not connected. Switch on approved leave sync and grant permission to add calendar events. If previously connected without permission, use Switch on / grant permission or Reconnect.
2. The employee requests one future working day of leave. No Google event should appear while pending.
3. Sign in as the assigned approver and approve the request.
4. On the employee's My Leave > History, expect Approved and Synced to Google Calendar. Open the primary calendar of the exact Google account shown on My Profile. Expect one private, busy Out of Office event on the approved working day.
5. Approve an AM/PM half-day and verify the employee's scheduled session appears. Approve multi-day leave and verify working days only.
6. Approve cancellation of the test leave; expect the event to disappear. Rejected/cancellation-pending leave must not change the calendar.
7. If not synced, capture the displayed status and the relevant Vercel server log error code (no secret values). Use the appropriate profile permission/reconnect action or Retry sync in My Leave. Pending retries respect the queue's delay.

## Validation
82 Google integration unit tests passed using Node 24's experimental TypeScript transform and a local import-alias resolver. The tests use mock Google responses; no live Google or Supabase test was performed. Full npm install was unavailable in this workspace (packages not cached). The broader suite previously passed 318 checks, with two suites unable to load Next.js/Supabase dependencies. Run the normal npm checks before deploying.
