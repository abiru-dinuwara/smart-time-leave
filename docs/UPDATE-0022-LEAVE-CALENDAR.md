# Update 0022 — Approved leave blocked automatically in the employee's Google Calendar

An employee switches this on once in **My Profile → Connected accounts → Google Calendar**. After that,
every working day of their **approved** leave is blocked in their own Google Calendar, and the event is
removed again if the leave is cancelled. Nothing else about the application changes: leave requests,
balances, approvals, timesheets, suggestions and Jira all behave exactly as before.

## What the employee sees

| Step | What happens |
|---|---|
| Switch on | Google asks once for permission to add events to the employee's own calendar. Upcoming approved leave is queued straight away. |
| Request leave | Nothing is written to the calendar: pending, draft and rejected leave never produce an event. |
| Approver approves | The existing approval and timesheet workflow runs first. Only then is the calendar updated. |
| Look at My Leave | Each approved request shows one plain state: *Synced to Google Calendar*, *Calendar sync pending*, *Calendar sync failed* (with **Retry sync**), *Calendar connection expired. Reconnect to retry.*, *Removed from Google Calendar* or *Still in Google Calendar — remove it there*. |
| Cancel approved leave | When the cancellation is **approved**, the events are deleted. A pending or rejected cancellation changes nothing. |

The event itself: title **Out of Office**, shown as **busy**, **private**, no attendees and no invitations,
no leave type and no reason. A full day is an all-day event; a half-day blocks exactly the morning or
afternoon session of that employee's own working schedule (overrides and breaks included, in the company
time zone — no times are hard-coded). Non-working days and company holidays inside a period get no event.

## How it is kept reliable

* `leave_time_records` — the absence records the application already treats as authoritative — stay the
  single source of truth. A trigger turns each change into a row in a durable outbox
  (`leave_calendar_events`): one row per leave **day**, holding what the calendar should show
  (`present` / `absent`) and the Google event id once there is one.
* Google is **never** called inside the approval transaction. A Calendar failure can therefore never undo
  an approval or a cancellation; it only leaves the day queued.
* Work is attempted: immediately after a decision, when the employee opens My Leave, in the daily
  scheduled run, and when the employee presses **Retry sync**.
* Duplicates are impossible: one row per (leave request, day); the event id is derived from that row, so a
  create that timed out is turned into an update of the same event; two workers cannot claim one day
  (`for update skip locked`); a day already correct in Google is left alone.
* Temporary problems (rate limit, network, Google 5xx) back off and are retried up to six times; after
  that the day is marked failed and the employee is told **once**. An expired authorisation marks the
  connection for reconnection.
* An event the employee deleted by hand is recreated the next time that day legitimately changes; an event
  that is already gone counts as deleted.

## Permissions

The base connection keeps the read-only scope used for timesheet suggestions. Switching leave sync on asks
Google — with **incremental authorisation**, so nothing already granted is lost — for one extra scope:

```
https://www.googleapis.com/auth/calendar.events.owned
```

This is the narrowest Google scope that can create, change and delete events on a calendar the person
owns. The broader `calendar` and `calendar.events` scopes are **not** used. An employee who never switches
the feature on keeps read-only access and is never asked for anything extra.

**Google Cloud console** (Google Auth Platform → Data access) must list all four scopes:
`openid`, `.../auth/userinfo.email`, `.../auth/calendar.events.readonly`, `.../auth/calendar.events.owned`.
Adding the fourth was done for this project on 17 December 2026. No new OAuth client, callback URL or
environment variable is needed: `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `GOOGLE_REDIRECT_URI`,
`INTEGRATION_TOKEN_ENCRYPTION_KEY`, `SUPABASE_SERVICE_ROLE_KEY` and `CRON_SECRET` are reused unchanged.

## Timesheet suggestions are not affected

Every event this application creates carries a private marker
(`extendedProperties.private.stlApp = smart-time-leave`). The suggestion importer skips those events by
that marker, never by their title, so approved leave can never be suggested as worked time — even if the
employee renames the event. Google and Jira suggestions, and their duplicate rules, are unchanged.

## Database

* Migration: `supabase/migrations/0022_leave_calendar_sync.sql` (additive; needs 0019 and the leave
  updates; stops if already applied).
* Rollback: `supabase/rollback/0022_rollback.sql`. It keeps the Google event ids in
  `leave_calendar_events_0022_saved` (locked down, no policy) because those events are still in people's
  calendars, and it leaves leave, absence records, balances, timesheets and connections untouched.
  Deploy the previous application build first, or at the same time.
* Order on production: back up → apply 0022 only → check row-level security and privileges → deploy.
* Row-level security: an employee sees only their own rows. Managers, HR and administrators see **no**
  calendar rows, no event ids and no tokens; the worker functions are service-role only.

## Scheduled runs

The deployment plan (Vercel Hobby) allows two scheduled jobs in total, and both are in use
(daily reminders, weekly Atlassian privacy report). The leave-calendar sweep therefore rides along inside
the existing daily `/api/cron/reminders` run instead of taking a third slot. Days that fail in between are
picked up by that daily run, by the employee's own page load, or by **Retry sync**.

## Tests

* Database: `supabase/tests/104_update_0022_tests.sql` (58 checks) and `104_concurrency_0022.sh` (4 checks)
  cover full-day, morning, afternoon, multi-day, holidays, non-working days, schedule overrides, past days,
  pending and rejected leave, cancellation (pending, approved), repeated synchronisation, two workers at
  once, a crashed worker, retries and back-off, exhausted attempts, revoked authorisation, switching off,
  removing events, disconnection, employee isolation and privileges.
* Application: `leave-events.test.ts` (8), `leave-calendar.test.ts` (14), plus the calendar, OAuth and
  service suites — 316 unit tests in total, with Google mocked.

## Limitations

* **No real Google end-to-end run yet.** Everything above is proven against a local PostgreSQL and a mocked
  Google. The first real event is created when an employee switches the feature on and a leave request of
  theirs is approved.
* The Google app is still **unverified** for these sensitive scopes, so employees see Google's "unverified
  app" screen and must choose *Advanced → Continue* once. Verification is a separate Google process.
* Retries run **daily**, not every few minutes, because of the two-job limit on the current plan.
* A recreated event (after the employee deleted it by hand) gets a new event id; the old one is forgotten.
* Events are created only for today and future days: approved leave that is already in the past is never
  back-filled.
* If the employee disconnects Google Calendar while events exist, those events stay in their calendar and
  this app can no longer remove them. The leave list says so, and **Remove my leave events** before
  disconnecting avoids it.
* Changing a working schedule for a day that is already synced updates that event; the recorded leave
  consumption and the absence records themselves are not changed by this feature.
