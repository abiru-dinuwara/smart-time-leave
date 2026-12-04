# UPDATE 0006 — Core Business Logic & Data Synchronisation

This update makes the hours, leave and availability numbers **correct and
consistent** across the whole app, and connects approved leave to the daily
timesheet. It is **additive**: migrations `0001`–`0005` are unchanged, all
existing data is kept, the six roles and the 0005 approval routing are
preserved, and the previous behaviour is the default until an administrator
opts in to the new options.

Baseline: UPDATE 0005. New migration: `supabase/migrations/0006_core_time_leave_sync.sql`.

---

## What changed, in plain terms

### 1. A real working schedule (exact minutes)
The company now has a configurable **working week**: which days are working
days (Mon–Sun), and the day start, break start, break end and day end — stored
as integer **minutes from midnight**, so hours are exact and never drift.
Everything that used to assume "8 hours, Monday–Friday" now reads this schedule:
hours-worked targets, leave-day counts, half-day amounts and availability.

Defaults are chosen to **preserve the old behaviour**: Mon–Fri, 09:00–18:00
with a 13:00–14:00 break (8 working hours), back-filled so the scheduled daily
minutes equal the previous `hours_per_day × 60`.

Individual people can be given a **different, effective-dated schedule**
(`employee_work_schedules`) — for example part-time days. The newest override on
or before a date applies; before any override the company default is used. Past
requests are never recalculated.

Set in **Policies & Holidays** (company default and back-dating: administrator;
per-employee overrides: HR/admin).

### 2. Configurable, bounded timesheet back-dating
By default a timesheet can still only be logged for **today** (exactly as
before). An administrator may allow up to **N recent working days** to be
back-dated. The window counts the employee's own working days (schedule +
holidays), never calendar days. One shared database rule — `timesheet_date_open`
— is used by the editable check, the insert trigger and the submit function, so
the UI, the server actions and the database always agree.

The timesheet page gains a **“Log a recent working day”** picker and a **This
week** tab.

### 3. Approved leave is reflected in the timesheet (no fake projects)
When leave is approved, the database writes system-managed **absence records**
(`leave_time_records`) for each working day it covers, with the right session
(full / morning / afternoon) and exact minutes from that day's schedule. These
are **not** time entries and do **not** use a fake "Annual Leave" project — so
project effort and logged hours stay clean. Cancelling or rejecting leave
revokes the records and restores the balance.

### 4. Work / leave conflict detection and resolution
If someone logs work on a day (or session) they are also on approved leave for,
it is caught:
- **Adding or moving** work into a leave session is **blocked** at entry time
  (Scenario A/C), while non-overlapping work is allowed (e.g. an afternoon entry
  on a morning half-day — Scenario B).
- When leave is approved **over work that already existed**, the work is **kept
  unchanged** and an **open conflict** is recorded (Scenario D).

Conflicts are never resolved silently. An **authorised approver** (the same
routing as the person's leave) resolves each one under **Approvals → Conflicts**,
recording how it was handled. Nothing the employee submitted is deleted.

### 5. Approved-leave cancellation workflow
Employees still **cannot** cancel approved leave directly. Instead they raise a
**cancellation request** (future approved leave only), which is **routed to the
same approver** as the original request. Approving it cancels the leave and
releases the balance and absence records; refusing it keeps the leave approved.
Nobody can decide their own cancellation. Under **My Leave** → *Request
cancellation*; decided under **Approvals → Cancellations**.

### 6. Accurate balances, including across the year boundary
Leave balances are counted **per calendar year**, and a request that spans
31 Dec → 1 Jan is **split**: each year is charged only its own working days.
Submission checks every year the request touches, under an **advisory lock** so
two overlapping requests can't both "spend" the same remaining days.

### 7. Team clash preview & schedule-aware availability
- **My Leave** shows **who else on your team is off** in the next 45 days
  (minimal info — names and dates only, never leave reasons). It is a heads-up,
  never an automatic block.
- **Team** and the manager dashboard show availability measured against each
  person's schedule: full / morning / afternoon leave, holiday, non-working day,
  pending leave, open conflict, and **available minutes** for the day.

---

## Database objects added by 0006

All functions are `SECURITY DEFINER` with `set search_path = ''` and fully
schema-qualified. Internal helpers are not executable by `authenticated`; only
the app-facing functions below are granted.

**Columns on `org_settings`:** `work_days smallint[]`, `day_start_min`,
`break_start_min`, `break_end_min`, `day_end_min`, `timesheet_backdate_days`
(all `NOT NULL` with safe defaults + `CHECK` constraints; validated again by the
`org_settings_validate` trigger).

**New tables (all with RLS, read-only to the app — only functions write them):**
`employee_work_schedules`, `leave_time_records`, `time_leave_conflicts`,
`time_leave_conflict_entries`, `leave_cancellation_requests`.

**Composite type:** `work_schedule`.

**App-callable functions:** `is_work_day`, `employee_working_minutes`,
`employee_working_minutes_between`, `employee_leave_minutes`,
`employee_available_minutes`, `my_work_schedule`, `timesheet_date_open`,
`request_leave_cancellation`, `decide_leave_cancellation`,
`resolve_time_leave_conflict`, `leave_sync_report` (HR/leadership/admin),
`team_leave_clash`, `team_availability`, `set_employee_schedule`,
`clear_employee_schedule`.

**Rewritten behaviour (same names, additive logic):** `timesheet_day_editable`,
`time_entry_daily_rules`, `submit_timesheet_day`, `_leave_balance`,
`leave_before_write`, `decide_leave`.

**Historical back-fill (idempotent):** absence records are created for all
existing approved leave, flagged `historical_estimate = true` because a past
schedule cannot be reconstructed exactly. Pre-existing work on those days
becomes a recorded conflict rather than being altered.

---

## Security notes

- RLS is **not** disabled or weakened anywhere; the service-role key is never
  used to bypass employee permissions.
- The new tables have **no** insert/update/delete grants for `authenticated` —
  they are written only by `SECURITY DEFINER` functions that check `auth.uid()`,
  membership and routing. Employees cannot forge absence records, conflicts,
  cancellations or schedule overrides.
- Conflict resolution and cancellation decisions reuse the 0005
  `can_decide_request` routing; nobody can act on their own request, and HR is
  not a fallback approver for ordinary employees.
- Approval history remains append-only (immutable triggers unchanged).
- `verify_0006_supabase.sql` is read-only and asserts all of the above on a
  real project.

---

## Tests

- 0005 baseline suite: unchanged (**129 pass / 3 fail**; the three are a
  pre-existing date-sensitivity in the seed data, not a regression — see
  `UPDATE-0006-PLAN.md`).
- 0006 suite (`supabase/tests/50_update_0006_tests.sql`): **80 pass / 0 fail**,
  run against the upgraded database to prove the upgrade preserves 0005 data and
  exercises every new behaviour listed above.
- Read-only project check: `supabase/tests/verify_0006_supabase.sql`.
- `npm run typecheck` and `npm run build` both pass.

Run locally (throwaway PostgreSQL, never Supabase):

```bash
PGHOST=localhost PGPORT=5432 PGUSER=postgres ./supabase/tests/run_local_tests.sh
```

---

## Conservative defaults (so nothing changes until you opt in)

- `timesheet_backdate_days = 0` → today-only, exactly as 0005.
- Default schedule equals the previous 8h Mon–Fri working day.
- Approved-leave cancellation is limited to **future** approved leave.
- Team clash is a **warning**, never an automatic rejection.
