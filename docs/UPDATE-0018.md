# Update 0018 — Leave assistant: employee schedule, per-year balances, reversed ranges, project milestones

Applies to: the "Describe your leave" box on **My Leave → + New leave request**.
Database: **one new migration, `0018_leave_assistant_calendar_milestones.sql`** (additive). Rollback: `supabase/rollback/0018_rollback.sql`.

The flow is unchanged: describe leave → clarify if needed → exact preview → **Use these dates** → normal leave form → employee submits → the assigned approver decides. The assistant never saves, submits or approves anything; submitting still runs every database check.

## What changed

| Area | Before | Now |
|---|---|---|
| Working days | Monday–Friday assumed in the browser code, plus a holiday list | The employee's **own** calendar from the database (`leave_assist_calendar()`): company working days, their effective-dated override for each date, holidays, morning/afternoon minutes. Saturday/Sunday working, weekdays off and schedule changes inside a request all work. No Monday–Friday fallback: if the calendar can't be loaded the assistant says so and the manual form stays usable. |
| Duration, "next working day", offsets | Mon–Fri arithmetic | Counted on the employee's calendar (same walk for "for 4 days", "2 days after …", "a week", "next working day"). All loops stay inside a 730-day window and stop at its edge. Durations are validated (1 – 400 days; half day only on one day). |
| Day count and balances | Parser compared against `leave_balance()` for one year | The final dates are sent to the existing `leave_request_preview()` — the same function the manual form uses — which returns, **per calendar year**, requested days, allowance, approved, pending and remaining. The assistant shows that breakdown and refuses (naming the year) only when a year's remaining balance would be below zero. A cross-year request is never rejected before this per-year check. |
| Unlimited vs missing data | Missing data behaved like "no limit" | "Unlimited" is shown only when the leave policy explicitly has no limit. A missing/odd answer (no policy row, figures that don't add up, a day count that differs from the dates) produces an error — never a confirmation. |
| Reversed range | End before start was silently dropped (1 day) | Asks which day is wrong (a last-day picker restricted to dates on/after the first day, plus a first-day picker). Nothing is swapped, dropped or turned into one day. What was understood (leave type, session) is kept. |
| Years | – | A written year is always used as written. A first day without a year = this year, or next year if it has passed (said in the preview). A last day without a year = the first day's year; only a range running over New Year (last day's month earlier, range ≤ 92 days) goes to the next year, with a note. Anything else that ends before it starts is asked about. |
| Stale answers | Answers kept when text was edited; late responses could overwrite | Every response carries a key of the text it answered; answers are only accepted with that key. The browser keeps a snapshot of the text, clears the result and answers when text is edited and ignores late responses. The server validates every answer (known keys, ISO dates, leave type, half, 1–400, event id format) and refuses unknown ones. |
| Deadlines vs milestones | "release", "launch", "go-live" … were all read as the project deadline | **Deadline** → project deadline. **Release / launch / go-live / delivery / handover / milestone** → real rows in the new `project_milestones` table. A missing release is never replaced by the deadline: the assistant says none was found and asks for a date, or lets the employee choose another available event explicitly. Several matches → asks which. The preview names the event, its type and its date. |

## Milestones

* New table `project_milestones` (project, name ≤ 120 chars, type `release | launch | go_live | delivery | handover | other`, date, created by). Unique per project + type + name.
* **Who can do what (enforced by row-level security and a trigger, not just hidden buttons):**
  * read — whoever can read the project (the policy asks the `projects` table itself, so it follows whichever project-visibility variant is installed);
  * add / change / remove — only the **Project Manager who manages that project**, and only while the project is active. HR, the CHRO, the CEO, other PMs, team members and employees outside the project are read-only or have no access.
* Maintained on **Projects → (a project)** in the new *Milestones* section (PM of that project: add, edit, remove; others: read-only list).
* Every add / change / remove is written to the audit log.
* **No data is invented.** Existing projects and deadlines are untouched and no milestone is created for any project. After deploying, PMs enter their release dates.
* The assistant only offers events from projects the employee is assigned to or manages (active projects, upcoming dates).

## Deploying

1. Back up. Rehearse on a staging copy.
2. Optional preflight: run the read-only `supabase/tests/verify_0018_supabase.sql` in the SQL Editor (rows "prerequisite" must be true; "schema 0018" are false before).
3. Apply only `supabase/migrations/0018_leave_assistant_calendar_milestones.sql`. It stops, changing nothing, if 0014 or `leave_request_preview()` (0011) is missing or if 0018 is already applied. It works with either project-visibility variant.
4. Deploy the matching app build. **Order matters in one direction only**: the new app needs 0018 (the assistant would report that the calendar can't be loaded, and the project page would show "needs database update 0018" for milestones). The old app keeps working with 0018 applied, because 0018 only adds objects.
5. Run the verify file again: every row should be true.

**Rollback** (`supabase/rollback/0018_rollback.sql`): removes the function, policies and triggers and *renames* the table to `project_milestones_0018_saved`, so no milestone data is lost; re-applying 0018 renames it back. Roll the app back first (the previous app build never reads the new objects).

## Limits to know about

* The assistant plans within 730 days from today (company time zone). The manual form accepts any date the database allows; beyond the window the assistant says so.
* The final day count/balance come from the database preview; a request that changes between the preview and submitting is checked again by the database at submit (including the past-date rule and overlaps).
* The assistant does not check team clashes or conflicts; the form's own preview still shows them.
* Milestones are maintained per project by its PM only; there is no bulk import.

## Tests

| Layer | Command | What it covers |
|---|---|---|
| Parser, orchestration (TypeScript) | `npm test` | 107 tests: schedules (Saturday working, weekday off, mid-request schedule change, holidays, half days), reversed/invalid ranges, year inference, per-year balances, failed retrieval, stale answers, answer validation, release vs deadline, multiple/missing releases |
| Type check | `npm run typecheck` | |
| Database | `PGHOST=… PGPORT=… PGUSER=… ./supabase/tests/run_local_tests.sh` (local throwaway PostgreSQL only) | everything before, plus `98_update_0018_tests.sql` (85 checks: the calendar agrees with `is_work_day()`/`employee_leave_days()` on every date for default, Saturday-working, Friday-off, override and mid-range change schedules; unequal and empty half-day sessions; Dec 31 + Jan 1 per-year balances; pending leave; unlimited; milestone permissions for every role; audit) on an upgraded database and a fresh install, a second-run stop, and a rollback/re-apply round trip that keeps milestone rows |

The TypeScript tests use a small test double of `leave_request_preview()` (`src/lib/leave-assist/test-support.ts`); the real function is exercised by the database tests.

### Tests that changed meaning

`parse.test.ts` previously contained a test, *"'after the PAY release' with no offset → next working day after the deadline"*, that required a release to be treated as the deadline. That is exactly the behaviour this update removes, so it now asserts the opposite (a release comes from a real release milestone, and when there is none the assistant asks). The balance test ("more than the balance → refuse") moved from the parser to `assist.test.ts` because balances now come from the database preview. The other original tests are unchanged in intent; the parser takes the employee's calendar instead of a holiday list.
