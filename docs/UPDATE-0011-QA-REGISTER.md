# UPDATE 0011 — QA Register

Every supplied audit identifier is listed (86), plus additional findings (EXTRA-###).
The 86 identifiers are **audit items, not 86 independent defects**: several describe the
same root cause from different angles (for example BUG-TS-02 and APR-02, BUG-TS-03 and
APR-03, PRJ-07 and SEC-02, ADM-07 and PRJ-08, BUG-FM-04 and PRJ-06). Overlaps are marked
"same root cause as …" and are counted once in the totals at the end.

Statuses: **Fixed** (confirmed in the 0010 code and corrected), **Already Correct**
(verified, no change needed), **Policy Decision Required** (see
UPDATE-0011-POLICY-DECISIONS.md; current behaviour preserved), **Runtime Verification
Required** (code change made or behaviour believed correct, but it needs a live
Supabase + browser check that could not be run here), **Deferred** (not done in 0011,
reason given). No item is **Blocked**.

Evidence: test names in `supabase/tests/90_update_0011_qa_tests.sql` carry the same IDs;
C1–C5 refer to `91_concurrency_0011.sh`.

## Leave

| ID | Finding (verified in 0010) | Status | Correction / evidence |
|---|---|---|---|
| BUG-LV-01 | `working_days()` counted Mon–Fri for everyone, ignoring employee schedule overrides | Fixed | `employee_leave_days()` uses the employee's effective schedule per date + holidays; used by `leave_before_write`, balances, approval. Tests BUG-LV-01 (Tue–Sat schedule). |
| BUG-LV-02 | Balances and generated leave hours used different day rules (balance Mon–Fri, absence minutes schedule-based) | Fixed | Both now schedule-based; balance per year uses the same function; holiday test. |
| BUG-LV-03 | Approved consumption recomputed live, so later holiday/schedule changes silently changed past balances | Fixed | `leave_consumption` snapshot per request/year at approval, immutable (guard trigger), released on cancellation; legacy back-fill from stored totals; uncertain cross-year splits flagged. Tests BUG-LV-03. |
| BUG-LV-04 | Team clash only for a fixed "today + 45 days" window, not the requested dates | Fixed | Form preview calls `team_leave_clash` for the exact dates/session (`previewLeave`). 45-day card kept as overview. Runtime Verification Required for the UI. |
| BUG-LV-05 | Only current-year balance shown; cross-year/future requests gave no preview | Fixed | `leave_request_preview()` returns each calendar year; page shows next-year balances when used. Tests BUG-LV-05. |
| BUG-LV-06 | Reason limit only in the browser; DB accepted any length | Fixed | `_check_text` in trigger + CHECK constraint (1,000); no truncation. Tests BUG-LV-06. |
| BUG-LV-07 | Half day on a session with 0 scheduled minutes accepted as 0.5 day | Fixed | Refused with a specific message. Tests BUG-LV-07. |
| BUG-LV-08 | Clash counted `distinct full_name` (two people with the same name = 1) | Fixed | Counts by user id; separate approved/pending people. Test BUG-LV-08. |

## Timesheets

| ID | Finding | Status | Correction / evidence |
|---|---|---|---|
| BUG-TS-01 | Work ending later than the current local time can be recorded today (verified: no check exists) | Policy Decision Required | POL-01. Unchanged. |
| BUG-TS-02 | Timesheet approval did not check what the approver reviewed | Fixed | `daily_timesheets.revision` bumped on every entry change/submission; `decide_timesheet_day(…, p_revision)` mandatory; old signature dropped. Tests BUG-TS-02, C2. |
| BUG-TS-03 | Timesheet with work overlapping approved leave could be approved | Fixed | Refused unless the conflict was explicitly accepted. Tests BUG-TS-03, C4. |
| BUG-TS-04 | Conflict could be marked "corrected"/"other" while the overlap remained | Fixed | Verified against entries; "Accept as-is" is the explicit, audited exception. Tests BUG-TS-04. |
| BUG-TS-05 | Users with time tracking off could still change entries via the API (only submit checked) | Fixed | Trigger refuses insert/update/delete; `timesheet_day_editable` false. Tests BUG-TS-05. |
| BUG-TS-06 | Task/description/break limits only in the browser | Fixed | Trigger + staged CHECK constraints (200/1,000/600). Tests BUG-TS-06. |
| BUG-TS-07 | After saving a back-dated entry the app redirected to `?correct=` (only valid for sent-back days) | Fixed | Redirect decided from the sheet's current status (`?date=` vs `?correct=`). Runtime Verification Required. |
| BUG-TS-08 | A back-dated day lost its 30-minute window right after submitting | Fixed | `editable` includes the open window for back-dated days. Runtime Verification Required. |
| BUG-TS-09 | Deadlines compared with `now()` (transaction start) after waiting on a lock | Fixed | `clock_timestamp()` in entry trigger and `timesheet_day_editable`. Test BUG-TS-09. |
| BUG-TS-10 | Leave approval/sync and entry edits on the same person could interleave | Fixed | Per-employee advisory lock `_lock_worktime` in entry trigger, submit, decisions, sync/revoke, conflict resolution. Tests C3, C4. |
| BUG-TS-11 | Week view showed "Nothing logged"/"Draft" for leave and closed days | Fixed | "On leave", "Holiday", "Upcoming", "(closed)" labels from `person_days`. Runtime Verification Required. |
| BUG-TS-12 | "Open" offered for any past working day, even outside back-dating | Fixed | "Open" only when `timesheet_date_open` is true or the day was sent back; otherwise read-only "View". |
| BUG-TS-13 | Week view fixed to the current week | Fixed | `?tab=week&week=` with previous / this / next navigation. |

## Forms

| ID | Finding | Status | Correction / evidence |
|---|---|---|---|
| BUG-FM-01 | Blank allowance saved as unlimited | Fixed | Explicit "No annual limit" checkbox; blank = error; RPC requires `days_per_year` key. Tests BUG-FM-01. |
| BUG-FM-02 | Blank back-dating days became 0 (`Number('')`) | Fixed | Blank rejected (settings, project hours, break). |
| BUG-FM-03 | Blank organisation name silently became "My Company"; long name truncated | Fixed | App + DB reject blank/over-long. Tests BUG-FM-03. |
| BUG-FM-04 | Any project status other than "archived" became "active" | Fixed | Unknown status rejected. Same root cause as PRJ-06. |
| BUG-FM-05 | Any leave intent other than "draft" was treated as submit | Fixed | Explicit intents `draft/submit/resubmit/edit_pending`, checked against current status. Unit check. |
| BUG-FM-06 | `.slice()` truncation in many actions; `maxLength` on textareas cuts pasted text | Fixed | All `.slice` removed from actions (errors with counts instead); `LimitedText` counter without `maxLength` on leave reason and work description. Short single-line fields keep `maxLength` (see limitations). |
| BUG-FM-07 | Load errors displayed as empty lists / zero counts | Fixed | Error notices on leave, approvals, week, team, projects, settings, dashboard counts. Runtime Verification Required. |

## Administration

| ID | Finding | Status | Correction / evidence |
|---|---|---|---|
| ADM-01 | Account readiness warnings | Already Correct | `approval_routing_issues()` warnings on People/Hierarchy pages (0008–0010); submission without approver still refused. Stricter activation rule = POL-02. |
| ADM-02 | Deactivation/demotion of an approver showed only report counts | Fixed | `admin_account_impacts()` (reports, waiting requests, cancellations, conflicts, owned projects, own open items); explicit confirmation required. Blocking = POL-03. |
| ADM-03 | Duplicate check used `ilike` (wildcards `_`/`%`) on profiles only | Fixed | `admin_email_in_use()` exact lower/trim on profiles and auth.users; unique index on `lower(btrim(email))` when data allows. Tests ADM-03. |
| ADM-04 | Auth/profile partial failure; names silently truncated | Fixed (truncation) / Runtime Verification Required (partial failure) | Truncation removed; DB rejects over-long/blank names. Existing compensation (delete Auth user, honest message if that fails) kept; not atomic and documented as such. |
| ADM-05 | Result of `admin_record_account_created` ignored | Fixed | Failure reported to the administrator. |
| ADM-06 | Tracks-time checkbox defaulted on when moving from CEO/Admin | Fixed | Required Yes/No radio, no default for new or formerly exempt accounts. |
| ADM-07 | No warning when a PM owning projects is changed | Fixed (warning) | Owned active projects shown; confirmation required. Transfer workflow = POL-10. |

## Approvals

| ID | Finding | Status | Correction / evidence |
|---|---|---|---|
| APR-01 | Leave expected-content check was optional (`p_expected default null`) | Fixed | `decide_leave(id, decision, note, p_revision)`; null rejected; old signature dropped. Tests APR-01, C1. |
| APR-02 | Timesheet stale content | Fixed | Same root cause as BUG-TS-02. |
| APR-03 | Unresolved conflict protection | Fixed | Same root cause as BUG-TS-03. Cross-team decision still refused (test APR-03). |
| APR-04 | Actual correction verification | Fixed | Same root cause as BUG-TS-04; also note length now refused not truncated (test APR-04). |
| APR-05 | Decision notes truncated at 500 in the app, unlimited in DB | Fixed | App and all decision RPCs reject > 500. |
| APR-06 | Approval did not re-check days, overlap, balance | Fixed | Recalculated days must equal recorded days; overlap and balance re-checked. Tests APR-06. |

## Settings

| ID | Finding | Status | Correction / evidence |
|---|---|---|---|
| BUG-ST-01 | Past effective dates accepted silently | Fixed (warning) | Impact shown and explicit "historical correction" acknowledgement; audited as such. Prohibition = POL-07. |
| BUG-ST-02 | Applied schedule overrides could be hard-deleted | Fixed | Overrides effective before today cannot be removed (replace from a new date). Tests BUG-ST-02. |
| BUG-ST-03 | Nominal vs actual hours | Already Correct | Label already states the schedule is authoritative; exact minutes come from schedules. |
| BUG-ST-04 | Approved leave vs changed schedules | Fixed | Snapshots protect approved consumption; `leave_schedule_drift()` lists differences ("Leave to reconcile"). Auto-recalculation = POL-08. |
| BUG-ST-05 | CEO/Admin could be given a schedule | Fixed | `set_employee_schedule` refuses exempt roles. Tests BUG-ST-05. |
| BUG-ST-06 | Holiday changes with no impact information; blank names | Fixed | `holiday_change_impact()` shown before add/remove; DB requires name. Prohibition = POL-07. |
| BUG-ST-07 | Policy reductions with no impact information | Fixed (warning) | `leave_policy_impact()`; explicit acknowledgement. Prevention = POL-09. |

## Projects

| ID | Finding | Status | Correction / evidence |
|---|---|---|---|
| PRJ-01 | Dates optional | Policy Decision Required | POL-04; supplied dates validated. |
| PRJ-02 | Blank planned/earlier hours became 0 | Fixed | Blank rejected; explicit 0 still allowed (POL-05). |
| PRJ-03 | Deadline before start only checked in the app | Fixed | Trigger + staged CHECK. Test PRJ-03. |
| PRJ-04 | Name limit only in the browser; truncated | Fixed | Trigger + CHECK; no truncation. Tests PRJ-04. |
| PRJ-05 | Work outside project dates | Policy Decision Required | POL-06. Unchanged. |
| PRJ-06 | Invalid project status | Fixed | Same root cause as BUG-FM-04. |
| PRJ-07 | `project_hours()` returned every project's effort to any member | Fixed | HR/CHRO/CEO all projects; PM own projects only. Tests PRJ-07. |
| PRJ-08 | Ownership after role changes | Fixed (warning) | Same root cause as ADM-07; transfer = POL-10. |

## Dashboards

| ID | Finding | Status | Correction / evidence |
|---|---|---|---|
| BUG-DB-01 | Any approved leave covering today counted as "away" | Fixed | Manager dashboard uses `team_availability` full vs half day. |
| BUG-DB-02 | Weekly targets ignored leave | Fixed | Targets = scheduled minus approved leave (personal and manager views). |
| BUG-DB-03 | "Submitted today" denominator = all trackers | Fixed | Denominator = trackers scheduled today and not on full leave. |
| BUG-DB-04 | AM + PM leave not treated as full day | Fixed | `team_availability`. Test BUG-DB-04. |
| BUG-DB-05 | Team page dropped people who do not track time | Fixed | Filter removed. |
| BUG-DB-06 | Org overview: any leave = away; denominator included CEO/Admin | Fixed | `away_today` (full), `partial_today`, `workforce`. Test BUG-DB-06. |
| BUG-DB-07 | Unlimited leave displayed as 0 | Fixed | "Unlimited" shown. |
| BUG-DB-08 | Messages said HR/CHRO assign approvers | Fixed | Now "the System Administrator". |
| BUG-DB-09 | Approver name read via RLS could be missing | Fixed | `my_approver()` RPC. Test BUG-DB-09. |

## Security

| ID | Finding | Status | Correction / evidence |
|---|---|---|---|
| SEC-01 | `profiles_read` = any member reads all profile columns | Deferred | Directory, project assignment, approval and history screens depend on it; replacing it needs a scoped view plus tests across every screen — not safe to do blind without a live run. Proposed boundary in POL-11 notes. |
| SEC-02 | Project aggregate access | Fixed | Same root cause as PRJ-07. |
| SEC-03 | Executive raw leave access | Policy Decision Required | POL-11; access unchanged. |
| SEC-04 | Executive raw time-entry access | Policy Decision Required | POL-11; access unchanged. |
| SEC-05 | Database field limits | Fixed | Triggers + 16 staged CHECK constraints. |
| SEC-06 | Direct API validation | Fixed | Every rule above is enforced in triggers/RPCs (tests call SQL directly, bypassing the app); revision values are server-generated; schedule helpers closed (EXTRA-003). |

## User experience

| ID | Item | Status | Notes |
|---|---|---|---|
| UX-01 | Prevent invalid dates | Already Correct | `min` on leave pickers; last day follows first day. |
| UX-02 | Inline validation | Already Correct | Field errors on leave/entry forms (existing), extended messages. |
| UX-03 | Focus first invalid field | Fixed | `focusFirstInvalid` on leave and entry forms (client and server errors). |
| UX-04 | Preserve values after errors | Already Correct / partial | useActionState forms preserve values. Redirect-based forms (approvals, settings, people) lose typed text on a server refusal — limitation. |
| UX-05 | Preview working leave days | Fixed | Leave form preview. |
| UX-06 | Preview balance after request | Fixed | Per-year remaining after request. |
| UX-07 | Identify holidays / non-working dates | Fixed | Listed in preview. |
| UX-08 | Preview net worked hours | Deferred | Not implemented in 0011 (low risk; server computes hours). |
| UX-09 | Disable actions when windows expire | Already Correct | Countdown disables leave save; DB refuses late edits. |
| UX-10 | Confirm consequential settings changes | Fixed | Acknowledgements for policy reductions, holiday impact, historical schedules, account changes. |
| UX-11 | Prevent duplicate submissions | Already Correct | `SubmitButton`/pending disables; DB revisions and once-per-day submit refuse replays. |
| UX-12 | Empty vs failed loading | Fixed | Same root cause as BUG-FM-07. |
| UX-13 | Accurate success messages | Fixed | Intent-specific leave messages; exception vs corrected conflict messages; audit-failure message. |
| UX-14 | Mobile validation/navigation | Runtime Verification Required | No browser run possible here. |
| UX-15 | Refresh date restrictions across local midnight | Deferred | Server recomputes "today" per request; open pages are not refreshed automatically. |

## Additional findings

| ID | Finding | Status | Correction |
|---|---|---|---|
| EXTRA-001 | `getApprovalCounts` turned RPC errors into zero counts | Fixed | `error` flag + dashboard notice. |
| EXTRA-002 | Timesheet page said "Only today's timesheet can be submitted" even with back-dating enabled | Fixed | Message reflects the back-dating window. |
| EXTRA-003 | `employee_working_minutes`, `employee_leave_minutes`, `employee_available_minutes`, `is_work_day`, `employee_working_minutes_between`, `timesheet_date_open` were callable for **any** colleague (leave/schedule disclosure) | Fixed | Raw helpers revoked from app roles; the two app-used ones check self / assigned approver / HR / CHRO / CEO; new `person_days()` with the same check. Tests EXTRA-003. |
| EXTRA-004 | Conflict-resolution notes, cancellation reasons and review notes had no DB length limit | Fixed | Checked in RPCs + constraints. |
| EXTRA-005 | Leave days were not recalculated on resubmission, so a request could be approved with a stale amount | Fixed | Recalculated on every (re)submission (APR-06 test). |

## Totals

Primary status of each of the 86 audit identifiers (each identifier counted exactly once):

| Status | Count | Identifiers |
|---|---|---|
| Fixed | 70 | all LV (8), TS-02…13 (12), all FM (7), ADM-02…07 (6), all APR (6), ST-01/02/04/05/06/07 (6), PRJ-02/03/04/06/07/08 (6), all DB (9), SEC-02/05/06 (3), UX-03/05/06/07/10/12/13 (7) |
| Already Correct | 7 | ADM-01, BUG-ST-03, UX-01, UX-02, UX-04 (partial), UX-09, UX-11 |
| Policy Decision Required | 5 | BUG-TS-01, PRJ-01, PRJ-05, SEC-03, SEC-04 |
| Deferred | 3 | SEC-01, UX-08, UX-15 |
| Runtime Verification Required (primary status) | 1 | UX-14 |
| Blocked | 0 | — |
| **Total** | **86** | |

- Of the 70 "Fixed" identifiers, 7 share a root cause with another fixed identifier
  (APR-02, APR-03, APR-04, PRJ-06, PRJ-08, SEC-02, UX-12), so **63 distinct defects were
  confirmed and corrected**, plus **5 additional defects** (EXTRA-001…005).
- 6 "Fixed" items are warning/confirmation fixes whose stricter variant is a policy
  decision (ADM-02 → POL-03, ADM-07/PRJ-08 → POL-10, BUG-ST-01/06 → POL-07,
  BUG-ST-04 → POL-08, BUG-ST-07 → POL-09).
- UI parts of BUG-LV-04, BUG-TS-07, BUG-TS-08, BUG-TS-11, BUG-FM-07 and ADM-04 still need
  the manual browser check in UPDATE-0011.md §16 (no live Supabase/browser was available).
