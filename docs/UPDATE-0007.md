# Update 0007 — Five-day timesheet window, frozen days, My Active Projects, UI

Database migration: **`supabase/migrations/0006_five_day_timesheet_lock_project_dashboard.sql`**
(new file; no earlier migration was edited).

---

## A. Problems found

| # | Existing behaviour | Root cause | Files | Severity |
|---|---|---|---|---|
| 1 | Time could only be logged and submitted for **today**; yesterday was refused. This conflicts with the five-day window. | `work_date = org_today()` rule in `timesheet_day_editable`, `time_entry_daily_rules`, `submit_timesheet_day` | 0003, 0005, `timesheet/page.tsx`, `timesheet/actions.ts` | High (business rule) |
| 2 | A day sent back with "changes requested" stayed editable **forever**. | `status = 'changes' → true` with no deadline | 0003 `timesheet_day_editable`, 0005 trigger | High |
| 3 | Any member could read **every project** (name, description, budget) through the API, including projects they have nothing to do with. `project_hours()` returned hours for all projects. | `projects_read using (is_member())` | 0002, 0001 | High (data exposure) |
| 4 | A user with time tracking switched off could still insert time entries directly (only submission checked `tracks_time`). | Trigger and RLS did not check `tracks_time` | 0005 trigger | Medium (security) |
| 5 | Approved leave and holidays had no link to timesheets; nothing could tell a missing day from a leave day. | No calendar logic | — | Medium |
| 6 | The working week was hard-coded to Monday–Friday. | `working_days()` used `isodow < 6` | 0001 | Low |
| 7 | 3 of the 132 existing database tests failed during certain weeks. | Seed data used fixed dates (14–17 Dec 2026) that collide with dates the tests book relative to today | `supabase/tests/20_seed_after_0004.sql` | Low (tests only) |
| 8 | Some queries used `select('*')` or relied only on RLS for the user filter (no index use). | — | settings, audit, notifications, layout | Low (performance) |
| 9 | The countdown could only show minutes:seconds, so it could not show a five-day deadline. | — | `timesheet/Countdown.tsx` | Low (UI) |

## B. Implemented changes

### Five-day automatic timesheet lock
- For work date **D**, the employee may add, edit, delete and submit until **00:00 company time on D + 5**: 10 Dec → last day 14 Dec → frozen from 15 Dec 00:00. These are calendar days, not working days.
- The window length is set in `org_settings.ts_submit_window_days` (default 5, range 1–31; editable under **Policies & Holidays → Organisation**).
- **Automatic, with no scheduled job:** every write is checked against `now()` and the company time zone when it happens. The browser clock is never used.
- **The earliest deadline wins:** draft until the deadline; after submitting, 30 minutes (from the database submission time) and never past the deadline; approved/rejected never.
- One rule, `_ts_lock_reason()`, feeds RLS (`timesheet_day_editable`), the entry trigger and `submit_timesheet_day`, so they cannot disagree. Every refusal gives a plain-language reason.
- **Controlled exception, approver only:**
  - *Request changes* opens a correction window (`ts_correction_window_days`, default 2). If it reaches past the normal deadline, it is written to the timesheet history (*Correction window granted*) and the audit log.
  - New `reopen_timesheet_day(user, date, reason)` reopens a frozen unsubmitted or missing day. A reason is required, the same approval routing applies, and you can't use it on your own timesheet. It is recorded in history and the audit log, and the employee is notified.
  - Employees can never reopen their own days (no table privilege, no function path).
- Only the timesheet date is frozen. The account and the rest of the app keep working.

### One daily timesheet across all roles
- `daily_timesheets_one_per_day UNIQUE (user_id, work_date)` from 0003 is kept unchanged. No second submission system was added.
- The same functions apply to every role. `tracks_time` remains the only switch (now also enforced on entry inserts).
- Double clicks, second tabs and parallel requests are blocked by a row lock in `submit_timesheet_day`. Parallel first entries are blocked by `insert … on conflict do nothing` on the unique key. Both were tested with 8 real parallel sessions.

### Approved leave and non-working days
- New `timesheet_calendar(from, to [, user])` returns one row per date with a state: `not_started`, `draft`, `submitted`, `approved`, `rejected`, `changes`, `frozen`, `missing`, `leave`, `holiday`, `non_working`, `future`, `before_start` or `not_tracked`.
- Approved **full-day** leave, company holidays and non-working weekdays are *not required* and never shown as missing or frozen. Pending or draft leave does not count.
- Approved **half-day** leave: still required, with half the daily hours expected.
- Working week: `org_settings.working_weekdays` (default Mon–Fri). Leave day counts use the same setting, so nothing changes with the default.
- Days with **no** timesheet row are reported as `not_started` or `missing`. Nothing is ever shown as submitted unless it was.

### Employee dashboard: My Active Projects
- New `my_active_projects()` lists projects that meet all of these:
  - the project status is `active`
  - the user's project membership is **active**
  - the start date is not in the future (or there is none)
- Overdue projects stay listed (flagged) until archived.
- Each card shows: code, name, status, description, PM, start date, deadline, your assignment date, team count and teammates (**name and position only**), and your own logged hours. A progress bar appears only when the project has planned hours (approved effort against plan); no percentage is invented.
- Empty state: *"You are not currently assigned to any active projects. Contact your Project Manager for an assignment."*
- **Security:** `projects_read` now uses `can_read_project()`:
  - HR, leadership and admin: all projects
  - the project's PM
  - current or past team members, and anyone who logged time on it
  - line managers of people who logged time on it (they review those timesheets)
- An unrelated project id returns no rows. `project_hours()` is filtered the same way. PM, HR, leadership and admin project management is unchanged (tested).

### Approver tools
- **Approvals → Frozen days** tab: frozen or missing days of the people you approve (`team_frozen_days()`, same routing as approvals), each with a *Reopen for correction* form that requires a reason.

### UI/UX
- **Timesheet:**
  - *Open days* strip with the status of every day in the window
  - date heading and deadline box with a live countdown ("Submit within 1d 12h"; "Editing closes in 4:12")
  - grey **Frozen** state with the reason
  - notices for approved leave, holidays, half-day leave and corrections
  - expected hours for the day
  - Edit/Submit buttons are shown only when the database would accept the action
- **History:** *Days that needed a timesheet* summary (submitted, frozen or missing, leave or holiday) plus a list of frozen days. Unsubmitted drafts past their deadline are labelled *Frozen · not submitted*.
- **Dashboard order:**
  - welcome
  - work summary (today's status, hours today, hours this week, submission window)
  - My Active Projects
  - leave overview with balance bars and recent requests
  - pending actions, including days closing soon and frozen alerts
  - recent activity
- **Design system (same identity):**
  - typography scale tokens (`--fs-*`)
  - larger touch targets and 16 px inputs on touch screens (no iOS zoom)
  - focus rings on card-style links
  - horizontally scrolling day strip on phones
  - `forced-colors` support
  - new styles for project cards, day strip, deadline box and frozen list
- **Settings:** submission window, correction period, and working days as toggle pills.

### Performance
- The timesheet page uses one calendar call instead of separate holiday, leave and stale-draft queries. The dashboard dropped two queries (today's sheet, week entries), because the calendar covers them.
- Explicit `user_id` filters on notifications (index use). `select('*')` replaced with column lists.
- New indexes:
  - `project_members(employee_id, project_id)`
  - `time_entries(user_id, project_id)`
  - `notifications(user_id, created_at desc)`
  - `leave_requests(user_id, start_date, end_date) where approved`
  - `daily_timesheets(user_id, work_date) where status = 'changes'`
- Checked and **not** duplicated (they already exist):
  - `daily_timesheets(user_id, work_date)` (unique constraint)
  - `time_entries(user_id, work_date)`
  - `project_members(project_id, employee_id) where active`
  - `project_members(employee_id) where active`
- All data pages stay dynamic (they read the login cookie), so nothing is cached across users. Every timesheet, approval and project action revalidates the layout, so dashboards and badges refresh.

## C. Modified files

| File | Change |
|---|---|
| `supabase/migrations/0006_five_day_timesheet_lock_project_dashboard.sql` | **New.** Everything in section D |
| `supabase/tests/50_five_day_projects_tests.sql` | **New.** 144 tests |
| `supabase/tests/60_concurrency.sh` | **New.** Real parallel-session tests |
| `supabase/tests/verify_0006_supabase.sql` | **New.** Read-only check for your Supabase project |
| `supabase/tests/run_local_tests.sh` | Runs 0006, 50, 60; prints totals and failures |
| `supabase/tests/20_seed_after_0004.sql` | Seed leave dates relative to today (fixes 3 date-dependent failures) |
| `supabase/tests/40_role_tests.sql` | One test updated: "yesterday refused" → "today − 5 refused" (rule changed on request) |
| `src/lib/timesheet.ts` | **New.** Calendar fetch, lock messages, deadline helpers |
| `src/components/ProjectCard.tsx` | **New.** Project card |
| `src/lib/types.ts` | Settings fields, `correction_until`, `DayState`, `CalendarDay`, `ActiveProject` |
| `src/lib/auth.ts` | Loads the new settings (with safe defaults) |
| `src/app/(app)/timesheet/page.tsx` | Rebuilt around the window (open days, deadline, frozen and leave states) |
| `src/app/(app)/timesheet/actions.ts` | Any date in the window; server-side lock messages; `?date=` |
| `src/app/(app)/timesheet/Countdown.tsx` | Days, hours and minutes; refreshes at zero |
| `src/app/(app)/timesheet/EntryForm.tsx` | Wording; busy state |
| `src/app/(app)/timesheet/TimesheetHistory.tsx` | Frozen/missing summary; frozen labels |
| `src/app/(app)/_dashboard/Personal.tsx` | New layout and My Active Projects |
| `src/app/(app)/approvals/page.tsx`, `actions.ts` | Frozen days tab, `reopenTimesheet` |
| `src/app/(app)/settings/page.tsx`, `actions.ts` | Timesheet rules and working days |
| `src/app/(app)/layout.tsx`, `notifications/*`, `audit/page.tsx` | Explicit filters and columns |
| `src/components/icons.ts` | `send` and `unlock` icons |
| `src/app/globals.css` | Tokens, touch targets, new component styles |
| `README.md` | Migration 0006 and verify script |

## D. Database changes (migration 0006)
- **Columns:**
  - `org_settings.ts_submit_window_days` (5)
  - `org_settings.ts_correction_window_days` (2)
  - `org_settings.working_weekdays` (`{1..5}`), all with check constraints
  - `daily_timesheets.correction_until`
- **New functions:**
  - `org_tz`
  - `timesheet_deadline`
  - `is_working_day`
  - `_ts_lock_reason` (private)
  - `timesheet_calendar`
  - `team_frozen_days`
  - `reopen_timesheet_day`
  - `can_read_project`
  - `my_active_projects`
- **Replaced functions:**
  - `timesheet_day_editable`
  - `time_entry_daily_rules`
  - `submit_timesheet_day`
  - `decide_timesheet_day`
  - `working_days`
  - `project_hours`
- **RLS:** `projects_read` → `can_read_project(id)`. `time_entries` policies are unchanged (they call the new `timesheet_day_editable`).
- **Privileges:** new functions are revoked from `anon` and `public` and granted to `authenticated`. `_ts_lock_reason` is private.
- **Existing data:** nothing is deleted. Days already sent back for changes get a fresh correction window (2 days) so they don't freeze the moment the migration runs. Old unsubmitted drafts are simply reported as frozen.
- The migration runs in one transaction and is safe to run twice (tested).

## E. Testing results (what actually ran)
- **Database:** `supabase/tests/run_local_tests.sh` on a throwaway local **PostgreSQL 16.15** with the project's Supabase stand-in. **281 passed, 0 failed**:
  - 132 existing tests
  - 144 new tests (five-day boundaries, time zone, 30-minute rule, approval lock, leave/holiday/weekend/half-day, both exceptions, one-per-day for Employee/Manager/PM/HR/Leadership/Admin, project visibility for every role, privileges)
  - 5 concurrency checks (8 parallel sessions: 1 timesheet; 8 parallel submits: 1 success, 7 refused)
- **Mutation check:** breaking the freeze rule and restoring the old open project policy made 17 tests fail, so the tests do detect regressions.
- **Re-running 0006** on an already-migrated database: no errors.
- **Leave assistant tests:** 22 / 22 pass.
- **TypeScript:** the **whole `src` folder (61 files)** type-checks with `strict` against stand-in definitions for React, Next.js and Supabase, and a planted error was caught. ⚠️ `npm run typecheck` and `npm run build` with the real packages were **not** run: the workspace had no access to the npm registry. Run them before deploying (section G).
- **Visual check:** static mock-ups of the new dashboard, timesheet and approvals screens, built with the real `globals.css`, were rendered in headless Chrome at 1440 px and 390 px wide. This is not the live app.

## F. Remaining issues
1. `npm run typecheck`, `npm run build` and an end-to-end run against a real Supabase project were **not** executed here (no package registry access). Please run them first.
2. **Profiles are still readable by every member** (existing `profiles_read`, including colleagues' e-mail). The dashboard only uses name and position, but the table itself is unchanged, because tightening it affects approvals, people and team pages. This is a policy decision; recommended as the next change.
3. Time logged on an approved leave day is **allowed** (not blocked); the day is simply not required. Blocking it would conflict with "approved leave cannot be cancelled".
4. Frozen states are **computed live**, not stored. There is no scheduled job, by design (not needed for enforcement). Reports can call `timesheet_calendar` or `team_frozen_days`.
5. Wide tables on phones scroll sideways rather than stacking.
6. Approvers see frozen days for the **last 30 days** only.

## G. Setup
1. **Back up** your Supabase database (Dashboard → Database → Backups), or test on a staging project first.
2. Supabase → **SQL Editor → New query** → paste all of `supabase/migrations/0006_five_day_timesheet_lock_project_dashboard.sql` → **Run**. It should say *Success*. Do **not** re-run 0001–0005.
3. Paste `supabase/tests/verify_0006_supabase.sql` → **Run**. Every row should show `ok = true`.
4. In the app folder (keep your `.env.local`):
   ```bash
   npm install
   npm run typecheck
   npm run build
   npm run dev
   ```
5. As an admin, open **Policies & Holidays** and check the time zone, the submission window (5) and the working days. Add any company holidays.
6. Optional, local only (never against Supabase):
   `PGHOST=localhost PGUSER=postgres ./supabase/tests/run_local_tests.sh`
