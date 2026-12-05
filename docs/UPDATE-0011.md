# UPDATE 0011 — QA, Validation and Business Logic Hardening

## 1. Release overview

A corrective release on top of update 0010. It adds no new business features. It makes the
database the authority for validation, stops approvals of content the approver never saw,
calculates leave with each employee's real working schedule, protects approved leave
balances from later configuration changes, removes silent truncation and silent defaults,
and corrects several dashboard figures.

Contents: one new migration (`supabase/migrations/0011_qa_validation_integrity.sql`),
application changes in 30 source files, three new database test files, an updated test
runner and a read-only Supabase verification script. Migrations 0001–0010 are unchanged.

**Status: implemented with verification limitations** — all database suites pass
locally; no live Supabase project or browser was available (see §13, §14).

Companion documents: `UPDATE-0011-QA-REGISTER.md` (every audit item),
`UPDATE-0011-POLICY-DECISIONS.md` (POL-01…POL-12), `UPDATE-0011-TEST-RESULTS.md`.

## 2. Confirmed defects

Of the 86 audit items, 70 were confirmed in the 0010 code and fixed; they correspond to
63 distinct defects (7 items duplicate another root cause). 5 further defects were found
during the work (EXTRA-001…005). The most important:

- Leave days counted Monday–Friday for everyone, ignoring personal schedules (BUG-LV-01/02).
- Approved balances recalculated live, so a holiday/schedule change silently changed past
  consumption (BUG-LV-03).
- Leave approval's "expected content" check was optional; timesheet approval had none
  (APR-01, BUG-TS-02).
- Timesheets with work overlapping approved leave could be approved; conflicts could be
  marked "corrected" without correction (BUG-TS-03/04).
- Users not tracking time could still write entries through the API (BUG-TS-05).
- Text and break limits existed only in the browser; the app silently cut text with
  `.slice()` and `maxLength` (BUG-LV-06, BUG-TS-06, BUG-FM-06, SEC-05).
- Blank inputs silently became "unlimited", 0, "My Company" or "active" (BUG-FM-01…05,
  PRJ-02).
- Leave clash counted names, not people (BUG-LV-08); dashboards counted half-day leave as
  away and ignored leave in targets (BUG-DB-01…07).
- `project_hours()` exposed every project's effort to every member (PRJ-07).
- Per-person schedule and leave-minute functions were callable for any colleague
  (EXTRA-003).

The full list with evidence is in the QA register.

## 3. Implemented corrections

**Database (0011)**
- Schedule-aware `employee_leave_days()` used for request days, balances, preview and
  approval; zero-minute half days refused.
- `leave_consumption` snapshots per request and calendar year, created at approval,
  immutable, released (not deleted) on cancellation; balances read approved consumption
  from snapshots and pending reservations from live calculation.
- `revision` on `leave_requests` and `daily_timesheets`, bumped on every relevant change;
  `decide_leave(id, decision, note, revision)` and
  `decide_timesheet_day(user, date, decision, note, revision)` require it. The old
  signatures are dropped.
- Leave approval re-checks working days, overlap and balance (APR-06).
- Timesheet approval refused while an unresolved work/leave overlap exists; conflict
  resolutions "corrected"/"other" verified; "accepted" is an explicit, audited exception.
- Per-employee advisory lock (`_lock_worktime`) and `clock_timestamp()` deadlines.
- `tracks_time`, text limits, break limit, project name/dates, organisation name, holiday
  name, policy notes enforced by triggers and staged CHECK constraints.
- Read-only helpers: `leave_request_preview`, `person_days`, `my_approver`,
  `admin_email_in_use`, `admin_account_impacts`, `leave_policy_impact`,
  `holiday_change_impact`, `schedule_change_impact`, `leave_schedule_drift`; operator
  report `qa_0011_preflight()`; operator correction `operator_correct_leave_consumption`.
- Corrected `team_leave_clash`, `team_availability`, `org_overview`, `project_hours`.
- Settings: exempt roles cannot get schedules; overrides already in effect cannot be
  deleted; historical changes audited.

**Application**
- Live leave preview (working days, holidays, non-working days, per-year balance after the
  request, team clash for the exact dates).
- Explicit leave intents; approvals show and submit the exact revision displayed.
- No `.slice()` truncation; `LimitedText` counters instead of `maxLength` on long text.
- Blank numeric inputs rejected; explicit "No annual limit" checkbox; impact
  acknowledgements for policy reductions, holiday changes, historical schedules and
  disruptive account changes; required Yes/No for time tracking.
- Week view: navigation, leave/holiday/closed labels, correct Open/Correct/View actions.
- Back-dated entries keep their editing window and redirect correctly.
- Error notices instead of empty lists or zero counts.
- Dashboards use the corrected database functions.

## 4. Existing behaviour preserved

- Exactly eight roles; Leadership stays retired. Approval hierarchy unchanged:
  Employee/Team Leader/PM → Manager; Manager/HR → CHRO; CHRO → CEO; CEO and System
  Administrator have no personal workflow and no approver. No self-approval or
  cross-team approval (re-tested).
- System Administrator (admin@gmail.com) keeps exclusive authority over accounts, roles,
  hierarchy and technical settings and stays outside business approvals. 0011 creates,
  promotes, resets or changes no account; `operator_provision_admin` is untouched.
- 30-minute editing windows for timesheets and pending leave, request-changes and
  resubmission, back-dating rules, non-destructive cancellation, no deletion of leave,
  immutable approval history and audit log.
- Leave entitlement is still counted in days (full = 1, half = 0.5).
- RLS remains enabled on every table; no service-role key is used by the app; no new
  unrestricted privileged endpoint (operator functions are `service_role` only).
- All 0001–0010 test suites still pass unchanged.

## 5. Added and modified files

Added: `supabase/migrations/0011_qa_validation_integrity.sql`,
`supabase/tests/90_update_0011_qa_tests.sql`, `supabase/tests/91_concurrency_0011.sh`,
`supabase/tests/92_fresh_install_0011_tests.sql`, `supabase/tests/verify_0011_supabase.sql`,
`src/components/LimitedText.tsx`, `docs/UPDATE-0011*.md` (4 files).

Modified: `supabase/tests/run_local_tests.sh`, `README.md`, `src/app/globals.css`,
`src/lib/{auth,routing,types,validation}.ts`, `src/components/ApprovalTable.tsx`, and under
`src/app/(app)/`: `page.tsx`, `_dashboard/{ManagerSection,OrgSections,Personal}.tsx`,
`approvals/{actions.ts,page.tsx}`, `leave/{LeaveForm.tsx,actions.ts,page.tsx}`,
`people/{PersonForm.tsx,actions.ts,page.tsx,shared.tsx}`,
`projects/{actions.ts,page.tsx,[id]/page.tsx}`, `settings/{actions.ts,page.tsx}`,
`team/page.tsx`, `timesheet/{EntryForm.tsx,WeekView.tsx,actions.ts,page.tsx}`.

## 6. Database migration changes

0011 runs in one transaction and **stops without changing anything** if 0010 is missing or
0011 was already applied ("UPDATE 0011 STOPPED — nothing was changed…").

| Kind | Objects |
|---|---|
| New table | `leave_consumption` (RLS: own rows + legitimate viewers; writes only via triggers/operator function) |
| New columns | `leave_requests.revision`, `daily_timesheets.revision` (integer, default 1) |
| Replaced RPC signatures | `decide_leave(uuid,text,text,integer)`, `decide_timesheet_day(uuid,date,text,text,integer)` — old signatures dropped (the 0010 app build cannot approve after 0011) |
| Rebuilt functions/triggers | leave write trigger, decisions, cancellation, sync/revoke, conflict resolution, entry rules, submit, editability, balances, clash, availability, overview, project hours, schedule/holiday/policy RPCs |
| New triggers | `leave_zz_consumption`, `leave_consumption_guard`, `time_entries_zz_revision`, `holidays_validate`, `projects_validate`, `profiles_text`, `leave_policies_validate` |
| New CHECK constraints (16, staged) | `time_entries_task_len_chk`, `time_entries_description_len_chk`, `time_entries_break_max_chk`, `leave_requests_reason_len_chk`, `leave_requests_note_len_chk`, `lcr_reason_len_chk`, `lcr_note_len_chk`, `daily_timesheets_note_len_chk`, `tlc_note_len_chk`, `projects_name_chk`, `projects_description_len_chk`, `projects_dates_chk`, `org_settings_name_chk`, `holidays_name_chk`, `leave_policies_note_len_chk`, `ews_note_len_chk` |
| New index | `profiles_email_lower_key` unique on `lower(btrim(email))` — only if no duplicates exist |
| Privileges | execute revoked from app roles on `employee_working_minutes`, `employee_leave_minutes`, `employee_available_minutes`, `is_work_day`; `employee_working_minutes_between` and `timesheet_date_open` now check the caller may view the person |

## 7. Historical data handling

- **No historical record is modified, truncated or deleted.**
- Each CHECK constraint is added only if every existing row satisfies it; otherwise it is
  skipped and the rows are listed by `qa_0011_preflight()` / `verify_0011_supabase.sql`.
  Triggers apply the rules to new writes from the moment 0011 is applied; a legacy row that
  breaks a rule must be corrected the next time it is edited.
- Existing approved leave is back-filled into `leave_consumption` from the **stored** day
  total (`legacy_single_year`). A request spanning two years is split Mon–Fri; if the split
  matches the stored total it is `legacy_split`, otherwise `legacy_split_uncertain` and
  reported. Balances therefore do not change on upgrade.
- Pending requests whose stored days differ from the schedule-aware calculation are
  reported (`leave_days_drift`); they are recalculated when next submitted and re-checked
  at approval (an approver sees a refusal asking the employee to resubmit).
- Revisions start at 1 for every existing request and timesheet.
- Duplicate emails (case-insensitive) are reported and the unique index is skipped.
- 0011 prints a notice per review category and the snapshot counts.

## 8. Security changes

- Approvals bound to a server-generated revision (no stale or swapped content).
- All validation enforced in the database, not only the browser (SEC-05/06).
- `project_hours` scoped to HR/CHRO/CEO and the owning PM (PRJ-07/SEC-02).
- Per-person schedule/leave helpers closed to arbitrary colleagues (EXTRA-003).
- Exact email duplicate check across `profiles` and `auth.users` (ADM-03).
- New SECURITY DEFINER functions use `set search_path = ''`, check the caller, and
  operator functions refuse signed-in callers and are granted to `service_role` only.
- Unchanged and deliberately deferred: `profiles_read` (SEC-01) and executive raw
  visibility (SEC-03/04, POL-11).

## 9. Validation rules

| Field | Rule | Enforced in |
|---|---|---|
| Leave reason | required, ≤ 1,000 characters | form counter, action, trigger, CHECK |
| Decision / review / conflict notes | ≤ 500 characters | action, RPC, CHECK |
| Cancellation reason | required, ≤ 500 | action, RPC, CHECK |
| Leave dates | end ≥ start; at least one working day in the employee's schedule; half day only on a single day with scheduled minutes in that session | form, trigger |
| Leave intent | `draft`, `submit`, `resubmit`, `edit_pending`, matching the current status | action |
| Task | required, ≤ 200 | form, trigger, CHECK |
| Work description | required, ≤ 1,000 | form counter, trigger, CHECK |
| Break | 0–600 minutes, required | form, action, trigger, CHECK |
| Time entries | only for users with time tracking on | trigger, editability |
| Organisation name | required, ≤ 120; valid IANA time zone | action, trigger, CHECK |
| Back-dating days | required number (blank rejected) | action, DB |
| Leave allowance | number of days in half-day steps, or explicit "No annual limit" | action, RPC |
| Holiday name | required | action, trigger, CHECK |
| Project name | required, ≤ 120; description ≤ 1,000; deadline ≥ start; status `active`/`archived`; hours required (0 allowed) | action, trigger, CHECK |
| Person name/email | required, bounded (no truncation); email unique case-insensitively; time tracking explicit Yes/No | action, trigger, index |

No field is truncated anywhere; an over-long value produces an error naming the limit and
the current length, and the entered value is kept in the forms built on `useActionState`
(leave, time entry). Forms that redirect (approvals, settings, people) show the error but
do not keep typed text (§14).

## 10. Concurrency protections

| Race | Protection | Test |
|---|---|---|
| Requester edits while approver decides | revision check under row lock | C1 |
| Employee edits a submitted timesheet while approver decides | timesheet revision bumped by entry trigger | C2 |
| Leave approval vs new overlapping entry | per-employee advisory lock; entry waits then is refused | C3 |
| Entry save vs leave approval | lock; approval records an open conflict; timesheet approval refused | C4 |
| Two submissions for the last day of an allowance | balance lock (existing) re-checked with schedule-aware days | C5 |
| Deadline checked after waiting on a lock | `clock_timestamp()` | BUG-TS-09 |

## 11. Dashboard calculation definitions

- **Away today** — people whose approved leave covers today's full scheduled day (full-day
  leave, or AM and PM halves together). **Partially away** — approved half-day leave only.
- **Workforce** — active accounts excluding CEO and System Administrator.
- **Expected today** (submission denominator) — people who track time, have scheduled
  minutes today and are not away for the full day.
- **Weekly / daily target** — scheduled minutes in the period minus approved leave minutes
  (`person_days`).
- **Leave balance** — allowance − approved consumption (snapshots) − pending reservation,
  per calendar year; "Unlimited" when the leave type has no annual limit.
- **Team clash** — distinct people (by id) with approved or pending leave on any of the
  requested days/sessions, listed separately.
- **Project hours** — sum of approved and submitted entry hours per project, visible to
  HR/CHRO/CEO (all) and to the owning PM (own projects).

## 12. Deployment prerequisites

- Migrations 0001–0010 applied; at least one active System Administrator and CEO.
- A tested database backup (point-in-time recovery or `pg_dump`) taken immediately before.
- A staging copy of production to rehearse on.
- The 0011 application build ready; it must go live together with the migration (the old
  build calls the dropped decision signatures and the new build calls the new ones).

**Deployment steps**
1. **Backup** the production database and record the time.
2. **Preflight**: run `supabase/tests/verify_0011_supabase.sql` in the SQL Editor (read-only).
   Review the "data" and "review" rows.
3. **Staging**: restore the backup to staging, apply only `0011_qa_validation_integrity.sql`
   (SQL Editor, one run), run `verify_0011_supabase.sql` again — every "schema 0011" row must
   be true — and run `select * from public.qa_0011_preflight();` as the service role.
4. **Test schema** locally with `supabase/tests/run_local_tests.sh` (local PostgreSQL only;
   never against a shared database).
5. **Review historical data**: decide on each reported row (over-long text, drift, uncertain
   splits, duplicate emails, missing approvers). Correct data through the application or a
   reviewed script; do not edit 0001–0011.
6. Deploy the 0011 build to staging and complete the checklist in §16.
7. In a short maintenance window: apply **only** 0011 to production, then immediately deploy
   the 0011 build.
8. **Post-deployment**: run `verify_0011_supabase.sql`; check the 0011 notices; approve one
   leave request and one timesheet as a real approver; check dashboards.

## 13. Actual test results

See `UPDATE-0011-TEST-RESULTS.md`. Summary: the full local runner passed (exit 0) —
0011 QA 152/152, 0011 concurrency 5/5, fresh install through 0011 21/21, and all earlier
suites (132, 81, policy suite, 275, 217, 3/3, 20, 18) still pass. `npx tsc --noEmit` and
`npm run build` pass. No browser test and no Supabase run were possible.

## 14. Known limitations

- Not verified against a real Supabase project or in a browser (no environment available).
- SEC-01 (profile directory readable by all members), UX-08 (net-hours preview) and UX-15
  (open pages not refreshed at local midnight) are deferred.
- Forms that redirect after a server refusal (approval comments, settings, people) lose
  typed text; the error is shown.
- Short single-line inputs (codes, email, password, own name) still use the browser
  `maxLength`, which truncates pasted text in the browser; the server rejects over-long
  values sent directly.
- Account creation is not atomic across Supabase Auth and `profiles`; the existing
  compensation deletes the Auth user and reports honestly if that fails (ADM-04).
- Legacy rows that violate new rules are reported, not corrected; their CHECK constraints
  stay absent until the data is fixed and the constraint is added by a later reviewed step.
- Approved leave snapshots do not follow later schedule changes by design (POL-08);
  `leave_schedule_drift()` lists them.
- Policy items POL-01…POL-12 are not implemented.

## 15. Recovery guidance

- 0011 is one transaction: if it fails, nothing changed. Read the error, fix the cause, run
  it again.
- If problems appear **after** 0011 is applied, prefer a **forward fix** (a new migration
  0012) over rollback. Reverting the application alone does **not** undo the migration, and
  the 0010 build will fail on approvals because the old decision signatures were dropped.
- If rollback is unavoidable, restore the pre-deployment backup (point-in-time recovery to
  just before 0011) **and** redeploy the 0010 build together. Anything written after the
  restore point is lost and must be re-entered or recovered from the newer data; take a
  backup of the current state first so nothing is discarded unreviewed.
- Do not reset the database, recreate the administrator or edit earlier migrations as a
  recovery method.
- Incorrect consumption snapshots are corrected with
  `operator_correct_leave_consumption(request_id, year, days, reason)` (trusted operator
  only — refused for any signed-in user; the old and new values are written to the audit log).

## 16. Manual verification checklist

Run on staging with the 0011 build, using real accounts at each role:

- [ ] `verify_0011_supabase.sql`: every "schema 0011" row is true.
- [ ] Employee with a custom schedule (e.g. Tue–Sat): leave preview shows the correct
      working days, holidays and non-working days; balance after request per year.
- [ ] Cross-year request shows both years' balances.
- [ ] Half day on a session with no scheduled hours is refused with a clear message.
- [ ] Leave reason over 1,000 characters (pasted) is not cut; counter turns red; save refused.
- [ ] Manager opens a pending request, employee edits it, manager approves → refused with
      "edited by the requester"; after reload the new content can be approved.
- [ ] Same for a submitted timesheet edited during review.
- [ ] Timesheet with work overlapping approved leave cannot be approved until corrected or
      accepted; "Corrected" refused while overlap remains.
- [ ] Back-dated entry: after saving, the page stays on that date; window still open after
      submit.
- [ ] Week view: previous/next weeks; leave/holiday/closed labels; Open only where allowed.
- [ ] Settings: blank allowance refused; "No annual limit" explicit; reducing an allowance
      asks for acknowledgement; holiday add/remove shows impact; past schedule date requires
      acknowledgement; overrides in effect cannot be removed.
- [ ] People: deactivating a Manager with reports shows impact and needs confirmation;
      duplicate email in different case refused; time tracking must be chosen.
- [ ] Projects: blank hours refused; deadline before start refused; PM sees only own project
      hours; employees see none.
- [ ] Dashboards: half-day leave counted as partial; targets net of leave; unlimited shown.
- [ ] Simulated load failure (e.g. revoke network) shows an error, not an empty list.
- [ ] Mobile width: forms, counters, errors and week navigation usable (UX-14).
- [ ] System Administrator: can still manage accounts and hierarchy, has no approvals.
