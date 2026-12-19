# Regression fix — DEF-001 and DEF-002 (20 December 2026)

Base source: Smart_Time_Leave_Latest_Copy_Link.zip
SHA-256: 0bcfc74fd17a603fee0083510161229b77c0dc1dabcac9f209955facc7877713

## DEF-001: invalid report filters (STLA-M028)

The shared report parser now refuses malformed supplied filters rather than
silently turning them into unrestricted/default filters. Invalid project or
employee UUIDs, dates, years, statuses, leave types, oversized departments and
repeated supported filter keys produce validation errors. Missing or deliberately
empty optional filters still mean the documented default/all permitted values.
A syntactically valid but unknown ID stays a filter, so the database returns
matching records only. Both CSV and XLSX return HTTP 400 on invalid input.
The preview displays a clear warning, avoids the report RPC and hides downloads
until filters are corrected. Existing session and database role checks are
unchanged; this correction does not expand anyone's access.

## DEF-002: reminder schedule (STLA-M064)

The existing Vercel legacy Cron config invokes the daily reminder route once
per day, nominally 12:30 UTC (18:00 Asia/Colombo). Previously, if the saved hour
was 20:00, the only invocation skipped the run altogether.

- Daily mode sends eligible reminders on its scheduled invocation. It is still
  disabled unless the administrator enables reminders. The Settings page shows
  the fixed nominal time in the organisation time zone, including seasonal time
  changes, rather than offering an unsupported selectable hour. Actual timing
  can vary because of the hosting scheduler.
- Existing saved hours are retained as hourly-mode preferences. While daily
  mode is active, the settings action prevents stale/tampered forms from
  changing that preference and preserves it when saving the other settings.
  The existing reminder settings audit records that stored preference.
- When a hosting plan supports hourly legacy Cron, an operator may change
  only the reminders job in vercel.json to "30 * * * *" (or "0 * * * *")
  and redeploy. The Settings page then automatically restores the editable
  local hour. The runner waits until the selected hour and uses the first
  eligible invocation. Do not configure an hourly legacy cron on a daily-only
  plan. The delivered default remains the stable daily schedule.
- The existing per-recipient/per-kind/per-day database lock, on/off toggle,
  approval waiting threshold, email/Slack options, and Send reminders now
  action remain intact. Cron bearer-token authentication and the leave calendar
  retry sweep are unchanged. No new cron job or database migration is required.

## Verification

All tests ran against the corrected local source or a disposable test database,
with simulated provider calls. No real emails or Slack messages were sent, no
live calendar was modified, and no production database was accessed.

| Check | Passed | Failed |
| --- | ---: | ---: |
| Repository TypeScript tests (including 14 added regressions) | 357 | 0 |
| Targeted source/route/action test groups | 24 | 0 |
| Bundled SQL assertions (updates 0015–0023) | 498 | 0 |
| Additional SQL test groups | 12 | 0 |
| Total checks/groups | 891 | 0 |

All 24 migration files ran successfully in the disposable PostgreSQL-compatible
PGlite database (Supabase authentication stub). A populated 0014 to 0023 upgrade
preserved the synthetic profile, leave and timesheet data. TypeScript typecheck
and the standard Next.js production build passed.

The original M028 test now reports "Choose a valid project." without querying
report data. The original M064 simulation now sends on each of three daily
invocations instead of missing all three; separate hourly-mode coverage verifies
that a 20:00 preference is respected and duplicate runs send nothing again.
Actual Vercel execution and third-party service delivery still need a live
deployment verification. The 8 externally dependent cases from the previous QA
report have not been promoted to fully verified.

## Deploy / rollback

1. Back up the currently deployed source. Keep production environment variables
   and database credentials in their existing secure configuration.
2. Deploy this corrected archive using the existing project's normal process;
   there is no new migration, dependency or required environment variable.
3. Verify /reports as HR/CHRO with both valid and malformed filter URLs. Confirm
   invalid CSV/XLSX requests return 400, and valid reports remain scoped.
4. Verify System Settings shows the fixed daily time and allows other reminder
   settings to save. Confirm CRON_SECRET/service key are configured. Check the
   next scheduled run and reminder log with test recipients in a safe environment.
5. If a problem occurs, roll back to the previous source/deployment. Database
   rollback is not required for these changes because migrations are unchanged.
