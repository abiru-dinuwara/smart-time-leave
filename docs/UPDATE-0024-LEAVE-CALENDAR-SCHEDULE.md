# STLA-M070 — Synced half-day after a schedule change

## Cause confirmed in the supplied source

`set_employee_schedule` and `clear_employee_schedule` saved the schedule without requeuing existing `leave_calendar_events`. That queue was refreshed only when the approved absence record changed, or when upcoming leave was explicitly queued again. A successful event could therefore remain marked synced while Google retained the old session time. Refreshing History could not discover it because the page only starts the worker for pending rows; Retry only resets failed/orphaned rows.

The earlier schedule-change check in `104_update_0022_tests.sql` explicitly called `sync_leave_time_records` after saving the schedule. That extra operation hid the missing schedule hook and could recalculate stored absence minutes. The new regression uses the normal HR schedule RPC without that operation.

## Apply the fix

1. Open Supabase > SQL Editor for the app's database.
2. Run `supabase/migrations/0024_leave_calendar_schedule_refresh.sql` once, after the existing migrations through 0023. Keep the current web app: the production fix uses the same existing database RPC signatures, so an app redeploy is not needed to activate it.
3. As E1, open My Leave > History. Changed events are now pending; the existing page worker, Retry sync action or daily worker processes them. A schedule save queues the work; it does not call Google inside the schedule transaction.
4. Repeat STLA-M070 using a disposable future approved AM/PM leave. Compare the actual Google event boundaries and count before/after. Restore the schedule and refresh History again to sync the restored boundaries.

The migration also repairs existing stale future half-day rows, so an already-failing case can be retried immediately. It retains the outbox row and Google event ID, allowing the existing worker to PATCH that event instead of inserting another. Approved leave requests, consumption snapshots and absence records are not written by this migration.

## Behaviour covered

- Employee schedule insert, replacement and removal; company schedule changes.
- Effective dates and later overrides; full-day events remain all-day.
- Existing Google event IDs and outbox IDs retained.
- Repeated saves of the same effective times do not queue duplicate work.
- An in-flight job retains its lock; completion of its old window leaves the new window pending for a subsequent run.
- Calendar opt-out, missing Google permission and pending deletions remain respected.
- If the effective AM/PM session becomes empty, the existing event is retained and sync is marked failed with `schedule_session_empty` for review. Correct the schedule rather than repeatedly retrying an empty session. Approved consumption is preserved.

## Verification performed — 20 December 2026

| Check | Result |
| --- | --- |
| Original-code reproduction | New HR-workflow regression failed against migrations through 0023 |
| Existing stale data upgrade | Old AM window remained synced before migration; applying 0024 requeued the corrected window |
| Focused M070 database checks | 22 passed, 0 failed |
| Existing calendar-sync SQL suite | 58 passed, 0 failed |
| Existing capacity/reporting SQL suite | 61 passed, 0 failed |
| Application unit tests | 359 passed, 0 failed (Google API mocked) |
| TypeScript typecheck | Passed |
| Concurrent claim | Another connection's unchanged locked event did not block the worker |
| Duplicate migration attempt | Refused without applying changes |
| Test runner shell syntax | Passed |

Database checks ran against a disposable local PostgreSQL instance with the supplied Supabase auth stub and actual project migrations. HTTP payload checks verify AM/PM PATCH requests contain the new times and reuse the existing event URL. No real Supabase project or Google account was changed. These results do not count as a pass of the external-calendar manual test; complete step 4 after applying the migration.

Application test command used in this environment:

```sh
node --import tsx --test 'src/**/*.test.ts'
npm run typecheck
```

The direct Node test invocation avoids the tsx CLI's local IPC socket requirement in this environment. The project's test logic and dependencies are unchanged.

## Files changed

Production change:
- `supabase/migrations/0024_leave_calendar_schedule_refresh.sql`

Verification and instructions:
- `supabase/tests/106_update_0024_tests.sql`
- `supabase/tests/run_local_tests.sh`
- `src/lib/integrations/google/leave-calendar.test.ts`
- This document and `docs/testing/STLA_M070_Database_Results.json`.

The existing report and reminder fixes from your uploaded project are preserved.
