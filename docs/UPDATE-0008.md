# UPDATE 0008 — Strict seven-role organisation hierarchy & approval workflow

Migrations: `supabase/migrations/0008_organisation_approval_hierarchy.sql` (stage 1) and
`supabase/migrations/0009_organisation_approval_hierarchy_rules.sql` (stage 2).
Migrations 0001–0007 are unchanged.

> **Do not run these on a live database before reading [Deployment](#deployment).**
> 0009 needs an operator-reviewed role mapping for every active Leadership / Administrator
> account and refuses to run (changing nothing) without one.

---

## 1. Roles

There are exactly seven active roles.

| Stored value | Label | Approver of their own requests | Decides requests from |
|---|---|---|---|
| `employee` | Employee | assigned **Manager** | — |
| `leader` | Team Leader | assigned **Manager** | — |
| `pm` | Project Manager | assigned **Manager** | — (keeps project management) |
| `manager` | Manager | assigned **CHRO** | the Employees, Team Leaders and PMs assigned to them |
| `hr` | HR | assigned **CHRO** | nobody (HR operations only) |
| `chro` | CHRO | assigned **CEO** | the Managers and HR staff assigned to them |
| `ceo` | CEO | none — no personal requests | the CHRO(s) assigned to them |

### Removed roles

`leadership` (Leadership) and `admin` (System Administrator) are **retired**:

- PostgreSQL cannot drop enum values, so both stay physically in `public.app_role` so that old
  history rows (e.g. `leave_history.actor_role = 'admin'`) remain readable. The UI labels them
  "Leadership (retired role)" / "Administrator (retired role)".
- No profile may hold them (`profiles_retired_roles_chk` + the `profiles_hierarchy` trigger).
- They grant no permission anywhere: `me_role()` / `is_member()` return nothing for them, every
  policy and function was rebuilt without them, and the app refuses to sign such a profile in
  ("Your account still has a role that is no longer used").
- No other roles were added.

### Permissions by role

| Area | Who |
|---|---|
| Own timesheet, own leave, balances, reminders | everyone **except the CEO** |
| Approvals queue (leave, timesheets, cancellations, conflicts) | Manager, CHRO, CEO — only for people assigned to them |
| Approval history | approvers (people assigned to them + own decisions); HR and CHRO read-only, organisation-wide |
| People page | HR (not CHRO/CEO accounts), CHRO (not CEO accounts), CEO |
| Assign approvers | HR, CHRO, CEO (the CHRO's approver: CEO) |
| Change roles | **CEO only**, never to or from `ceo` |
| Grant / remove CEO access | trusted database operator only (`operator_set_role`, SQL editor) |
| Leave policies, holidays, per-employee schedules | HR, CHRO |
| Organisation settings, company working schedule, back-dating window | CHRO |
| Projects | PM creates and manages own projects; HR / CHRO manage any project team; CEO reads all |
| Employee overview (`/team`) | HR, CHRO, CEO (all people); Manager (assigned people) |
| Audit log | CEO |
| Organisation overview / reports | HR, CHRO, CEO |

Nobody can raise their own authority: on your own profile you can change only your name.
At least one active CEO must always remain.

---

## 2. Approval hierarchy

```
Employee ─┐
Leader ───┼──► assigned Manager ──► (Manager's own requests) ──► assigned CHRO ──► (CHRO's own) ──► assigned CEO
PM ───────┘                         HR ──────────────────────────► assigned CHRO
```

Applies identically to **leave requests, daily timesheets, leave-cancellation requests and
work/leave conflicts**.

- The approver is exactly the person in `profiles.manager_id`, and only while that person is
  **active**, **not the requester**, and holds the **required role**
  (`public._required_approver_role()`). This is checked live by `public._assigned_approver()`
  at every decision, so a former approver loses authority the moment the assignment changes.
- `manager_id` alone grants nothing: pointing at someone of the wrong role makes the request
  undecidable, never decidable by that person.
- No fallbacks, no HR route, no administrator override, no auto-approval, no delegation, no
  escalation, no multi-stage approval.
- Without a valid approver a person **cannot submit** (drafts and time entries can still be
  saved). Messages: "You do not have an assigned Manager / CHRO / CEO …".

### Reporting-relationship validation (database)

`profiles_validate_hierarchy()` (trigger `profiles_hierarchy`, BEFORE INSERT/UPDATE) rejects:

| Rule | Message |
|---|---|
| self as approver | "Nobody can be their own approver." |
| approver for a CEO | "The CEO has no approver." |
| inactive approver | "… is inactive" |
| wrong approver role | "A Manager must be assigned to an active CHRO. X is a CEO." (etc.) |
| circular relationship | "… circular reporting relationship …" |
| retired role | rejected |
| CEO with `tracks_time = true` | forced to false (and `profiles_ceo_no_time_chk`) |
| deactivating / demoting the last active CEO | "At least one active CEO must remain …" |

If a role changes and `manager_id` is left unchanged, the now-invalid approver is cleared
automatically (the person then needs a new approver).

`guard_profile_update()` enforces who may change what (see the permissions table).

### Reassignment after deployment

Trigger `profiles_reconcile` (AFTER UPDATE) calls `_reconcile_pending()` whenever a person's
approver, role or active status changes (and for the people reporting to someone whose role or
active status changed). Pending leave, submitted timesheets and pending cancellations are moved
to the new route **in place** (same ids, content, timestamps, resubmission counters and history),
the new approver is notified once ("N pending request(s) from X now await your approval."), and
requests that end up with no valid approver are written to the audit log and listed by
`approval_routing_issues()`. Nothing is ever decided automatically.

---

## 3. Legacy user migration

**No automatic conversion.** Leadership is *not* turned into CEO and Administrator is *not*
turned into an executive role. Instead:

1. 0008 creates `public.role_migration_plan` (RLS on, no policies, no grants — only the database
   owner / SQL editor can read or write it) and `public.legacy_role_preflight()`.
2. A trusted operator reviews every Leadership / Administrator account and writes one row per
   account: the new role (one of the seven), the new approver, and who reviewed it. Rows may also
   be written for any other profile whose approver must change (e.g. Managers who used to report
   to a Leadership user and must now report to a CHRO).
3. 0009 stops with `UPDATE 0008 STOPPED — nothing was changed …` and the list of unmapped accounts
   while any **active** Leadership / Administrator account has no unapplied mapping row.
4. When it runs, 0009 applies each row (audit: "Role mapping applied", actor "Update 0008
   migration"), sets `applied_at`, and validates every planned approver (wrong role / inactive →
   the whole migration rolls back).
5. **Inactive** unmapped Leadership / Administrator accounts become `employee` and stay inactive
   (audit: "Retired role removed").
6. CEO profiles get `tracks_time = false` and no approver.
7. All other users keep their role, id, name, email, department, memberships and schedules.
   Existing reporting lines that are not valid under the new rules are **not silently changed**:
   they are reported by `approval_routing_issues()` / the People page for HR or the CHRO to fix.

**First sign-up:** `handle_new_user()` now always creates an `employee`. The first account no
longer becomes an administrator. CEO / CHRO accounts are provisioned by a trusted operator:

```sql
-- SQL editor only. Refused for every signed-in app user. Audited as 'Role provisioned'.
select public.operator_set_role(
  (select id from public.profiles where email = 'ceo@yourcompany.com'), 'ceo', null, 'Initial setup');
select public.operator_set_role(
  (select id from public.profiles where email = 'chro@yourcompany.com'), 'chro',
  (select id from public.profiles where email = 'ceo@yourcompany.com'), 'Initial setup');
```

After that the CEO assigns all other (non-CEO) roles in the app.

---

## 4. Pending-request migration

0009 moves every **pending** leave request, **submitted** daily timesheet and **pending**
cancellation request to the new hierarchy:

- ids, content, submission timestamps, resubmission counters and all history rows are preserved;
  only `approval_route` changes (written under the transaction-local `app.routing_internal` flag);
- each moved item is audited ("Approval routing migrated", or "Pending request needs an
  approver" when the requester has no valid approver);
- each new approver receives one summary notification ("N pending request(s) were moved to you
  under the new approval hierarchy.");
- requests without a valid approver stay **pending** and appear in `approval_routing_issues()`;
  assigning the right approver moves them automatically;
- a pending request of someone who is now CEO is kept and reported as "needs operator review"
  (the CEO has no personal requests). The operator decides with the person, e.g.
  `update public.leave_requests set status = 'cancelled' where id = '…';` in the SQL editor;
- requests in "changes requested" keep their old route until resubmitted; the resubmission uses
  the new hierarchy;
- finished records keep their historical route, including `'hr'`, which is shown as
  "HR (before update 0008)". New route constraints (`leave_requests_route_chk`,
  `daily_timesheets_route_chk`, `lcr_route_chk`) allow `'hr'` only on finished records.

---

## 5. CEO restrictions

The CEO has no My Timesheet, Log Time, My Leave, Request Leave, leave balance, personal history or
personal reminders. Enforced at every layer:

| Layer | Enforcement |
|---|---|
| Data constraints | `profiles_ceo_no_time_chk` (CEO never tracks time), `profiles_ceo_no_approver_chk` |
| Triggers (also stop the service role / operator) | `time_entries_00_personal_guard`, `daily_timesheets_00_personal_guard`, `leave_00_personal_guard` (CEO leave insert always refused; CEO-owned leave may only move to cancelled) |
| RLS | `lr_insert` / `lr_update` require `_has_personal_workflow()` |
| Functions | `submit_timesheet_day` ("The CEO does not have a personal timesheet."), `request_leave_cancellation`, `timesheet_day_editable` (always false), `team_leave_clash` (empty) |
| Server actions | timesheet and leave actions use `requirePersonalWorkflow()` |
| Routes | `/timesheet` and `/leave` (direct URL) redirect the CEO to the dashboard |
| UI | no personal menu items, dashboard buttons or personal section |

---

## 6. UI changes (no redesign)

- **Navigation** per role (see permissions table); Approvals only for Manager / CHRO / CEO;
  Approval History also for HR (read-only).
- **Dashboards:** Employee / Team Leader / PM: personal section shows "Your timesheets, leave and
  cancellations go to your assigned Manager: *name*" or a warning when none is valid.
  Manager: team section with approvals from assigned people. HR: HR overview without approval
  stats, plus "Approval routing issues". CHRO: HR oversight + approvals from assigned Managers / HR
  + personal section. CEO: CHRO approvals + leadership overview, no personal section.
- **Approvals centre:** role-specific description, "Routed to Manager / CHRO / CEO · role" tags;
  cancellations and conflicts are filtered with the database's own `can_decide_request` /
  `can_decide_leave`. Badge counts include cancellations and conflicts.
- **History tables:** "Waiting for Manager approval (*name*)", or "No valid approver assigned";
  "Routed to …" / "via …".
- **People:** approver dropdown lists only active people of the required role ("Assigned
  Manager / CHRO / CEO"); hidden for CEO accounts; role selector only for the CEO and never offers
  CEO; warnings from `approval_routing_issues()`; HR cannot edit CHRO / CEO accounts.
- **Settings:** leave policies / holidays / schedules for HR and CHRO; organisation settings and
  company schedule for the CHRO. **Audit log:** CEO. **Projects:** PM creates own projects; no
  administrator owner picker.

---

## 7. Changed files

New:

- `supabase/migrations/0008_organisation_approval_hierarchy.sql`
- `supabase/migrations/0009_organisation_approval_hierarchy_rules.sql`
- `supabase/tests/65_role_mapping_fixture.sql` (local: reviewed mapping + legacy pending requests + snapshots)
- `supabase/tests/70_approval_hierarchy_tests.sql` (local: UPDATE 0008 regression suite)
- `supabase/tests/71_fresh_install_tests.sql` (local: fresh install 0001 → 0009)
- `supabase/tests/verify_0008_supabase.sql` (read-only check for Supabase)
- `docs/UPDATE-0008.md`

Modified:

- `README.md`
- `supabase/tests/run_local_tests.sh`
- `src/lib/types.ts`, `auth.ts`, `routing.ts`, `nav.ts`, `sign-in.ts`, `approval-records.ts`
- `src/components/ApprovalTable.tsx`
- `src/app/(app)/layout.tsx`, `page.tsx`
- `src/app/(app)/_dashboard/ManagerSection.tsx`, `OrgSections.tsx`, `Personal.tsx`
- `src/app/(app)/approvals/page.tsx`, `actions.ts`, `history/page.tsx`
- `src/app/(app)/people/page.tsx`, `actions.ts`
- `src/app/(app)/settings/page.tsx`, `actions.ts`
- `src/app/(app)/audit/page.tsx`, `team/page.tsx`
- `src/app/(app)/projects/page.tsx`, `[id]/page.tsx`, `actions.ts`
- `src/app/(app)/timesheet/page.tsx`, `actions.ts`, `TimesheetHistory.tsx`
- `src/app/(app)/leave/page.tsx`, `actions.ts`, `LeaveForm.tsx`, `LeaveHistory.tsx`

No dependency was added.

---

## 8. Database security changes (0009)

All functions are `security definer` with `set search_path = ''` and schema-qualified names
unless noted. Functions are rebuilt from their latest definitions (0006 / 0007), not older ones.

- **New helpers:** `_required_approver_role`, `_role_label`, `_route_label`, `_routing_internal`,
  `_has_personal_workflow` (granted to `authenticated` because RLS policies call it),
  `_assigned_approver`, `_reconcile_pending`.
- **Rebuilt for the hierarchy:** `me_role`, `is_member`, `manages`, `_approval_route`,
  `_leave_manager`, `_route_approvers`, `_leave_approvers`, `_require_approver`,
  `can_decide_request`, `can_decide_leave`, `_notify_route` / `_notify_approvers` /
  `_notify_leave_manager` (single assigned approver only), `_decide_refusal`,
  `leave_before_write`, `leave_after_write`, `decide_leave`, `cancel_leave`,
  `timesheet_day_editable`, `submit_timesheet_day`, `decide_timesheet_day`,
  `_detect_leave_conflicts`, `resolve_time_leave_conflict`, `request_leave_cancellation`,
  `decide_leave_cancellation`, `leave_balance`, `org_overview`, `leave_sync_report`,
  `team_leave_clash`, `team_availability`, `set_employee_schedule`, `clear_employee_schedule`,
  `save_leave_policies`, `can_manage_project`, `guard_profile_update`, `handle_new_user`.
- **Locking:** decide functions lock the requester and approver profiles (`for share`, ordered by
  id) and then the request row (`for update`), so a decision cannot race a reassignment.
- **Changed signatures:** `approval_records()` gains `assigned_approver_id`,
  `assigned_approver_name`; `approval_counts()` returns `leave_pending, timesheet_pending,
  cancellation_pending, conflict_pending`. New: `approval_routing_issues()` (HR / CHRO / CEO /
  operator), `operator_set_role()` (operator only; not granted to app users).
- **RLS:** `settings_admin` → CHRO; `profiles_update` → HR / CHRO / CEO (row rules in the guard
  trigger); projects insert/update → the owning PM; read policies on time entries, reviews,
  daily timesheets, leave, memberships, schedules, leave-time records, conflicts and cancellations
  use HR / CHRO / CEO instead of admin / leadership; `*_read_admin` policies dropped;
  `lp_write` / `hol_insert` / `hol_delete` → HR / CHRO; `audit_read` → CEO. RLS stays enabled
  everywhere; no policy was disabled.
- **Revoked from app users:** all internal helpers, including `_leave_manager` (granted in 0004).
- No service-role key is used or needed by the app.

---

## 9. Test results

Run on a disposable local PostgreSQL 16 server (never on Supabase) with
`PGHOST=… PGPORT=… PGUSER=postgres bash supabase/tests/run_local_tests.sh`:

| Suite | Result |
|---|---|
| 0005 role / routing suite (`40_role_tests.sql`, before 0008) | 132 passed, 0 failed |
| 0006 suite (`50_update_0006_tests.sql`) | 81 passed, 0 failed |
| 0007 atomic leave policies (`60_leave_policy_tests.sql`) | 4 passed, 0 failed |
| 0009 refuses to run without a reviewed mapping, changing nothing | OK |
| UPDATE 0008 suite (`70_approval_hierarchy_tests.sql`, upgrade path from 0007) | 275 passed, 0 failed |
| Fresh install 0001 → 0009 (`71_fresh_install_tests.sql`) | 20 passed, 0 failed |

App checks: `npm ci` ✔, `npm run typecheck` ✔, `npm run build` ✔ (Next.js 16, all 14 routes
compiled). There is no lint script in `package.json`.

**Not tested:** the app was not run against a live Supabase project, so route guards, menus and
dashboards were verified by code review, type checking and the production build — not by clicking
through the UI. `verify_0008_supabase.sql` was run only against the local test database.

### Coverage map (test names in `70_…` / `71_…` start with these numbers)

| # | Case | # | Case |
|---|---|---|---|
| 1–2 | Employee leave / timesheet approved by assigned Manager | 28 | Circular relationship rejected |
| 3–4 | Team Leader leave / timesheet approved by assigned Manager | 29 | Retired roles cannot be assigned; no HR route |
| 5–6 | PM leave / timesheet approved by assigned Manager | 30 | Unauthorised role / approver changes; last CEO kept |
| 7–8 | Manager leave / timesheet approved by assigned CHRO | 31 | Forged approval route refused |
| 9–10 | HR leave / timesheet approved by assigned CHRO | 32 | Direct table / RLS bypass refused |
| 11–12 | CHRO leave / timesheet approved by assigned CEO | 33 | CEO cannot create leave (even an operator) |
| 13 | Nobody approves their own request (every role) | 34 | CEO cannot create time entries / timesheets |
| 14 | Unassigned Manager cannot approve | 35 | CEO cannot submit a timesheet |
| 15 | Manager cannot approve another Manager | 36 | CEO personal routes / cancellations blocked |
| 16 | Manager cannot approve HR | 37 | CEO never tracks time (trigger + constraint) |
| 17 | HR approves nothing (incl. legacy HR user) | 38 | Reject requires a note |
| 18 | Team Leader approves nothing | 39 | Request changes requires a note |
| 19 | PM cannot approve project members | 40 | Resubmission follows the hierarchy |
| 20 | CHRO cannot approve Employee / Leader / PM | 41 | Leave cancellation routing and decision |
| 21 | Unassigned CHRO cannot approve | 42 | Conflict resolution by assigned approver only |
| 22 | CEO cannot approve Manager / HR | 43 | Notifications to the single assigned approver |
| 23 | CEO cannot approve Employee / Leader / PM | 44 | Counts and queues per role |
| 24 | Unassigned CEO cannot approve the CHRO | 45 | Existing pending requests migrated |
| 25 | Inactive approver cannot approve; orphan reported | 46 | History and finished decisions unchanged |
| 26 | Missing approver blocks submission (drafts allowed) | 47 | Projects permissions |
| 27 | Invalid reporting relationships rejected | 48 | Working schedules |
| 49 | Leave ↔ time sync on approval / cancellation | 50 | Atomic leave policies |
| 51 | New sign-ups (incl. the first) are Employees | 52 | Reviewed legacy mapping applied exactly |
| 53 | Users, profiles and related data preserved | 54 | Exactly seven active roles |

Plus: duplicate decisions refused, reassignment and promotion reconcile pending requests, HR /
CHRO / CEO operational permissions, operator-only provisioning and mapping table.

---

## 10. Deployment

> Nothing in this package deploys itself. Run these steps yourself, on a backed-up database.
> Never run `run_local_tests.sh` or any `00_…`–`71_…` test file against Supabase — they create
> fake users and delete data (each one stops itself if it detects Supabase).

1. **Back up** the database (Supabase → Database → Backups, or `pg_dump`).
2. Make sure 0001–0007 are applied.
3. **Run 0008** (`0008_organisation_approval_hierarchy.sql`) in the SQL editor. It only adds role
   values and the mapping table; it changes no data.
4. **Review legacy accounts:**

   ```sql
   select * from public.legacy_role_preflight();
   ```

5. **Write the reviewed mapping** (see [Required manual mapping](#11-required-manual-mapping)).
6. **Run 0009** (`0009_organisation_approval_hierarchy_rules.sql`) as a separate run. If it says
   `UPDATE 0008 STOPPED — nothing was changed`, add the missing mapping rows and run it again.
7. **Verify:** run `supabase/tests/verify_0008_supabase.sql`. Every `schema` / `security` /
   `data` row must be `ok = true`. Fix each `review` row (assign approvers on the People page or
   decide with the person what happens to requests flagged for operator review).
8. Deploy this app version only after 0009 (it relies on the new roles and on the new
   `approval_counts()` / `approval_records()` columns). An app deployed before 0009 shows wrong
   menus and counts; the previous app version does not know the new roles and must not be used with a 0009 database.
9. Sign in once with each role and check menus and approvals.

Rollback: restore the backup. (0009 runs in one transaction, so a failed run leaves the database
as it was after 0008; 0008 alone changes no data.)

---

## 11. Required manual mapping

For every **active** Leadership / Administrator account, and for any other account whose approver
must change, insert one row (SQL editor):

```sql
insert into public.role_migration_plan(profile_id, new_role, new_manager_id, reviewed_by, note) values
  ((select id from public.profiles where email = 'chief@yourcompany.com'), 'ceo',  null,
     'J. Smith, ticket HR-123', 'Former Leadership'),
  ((select id from public.profiles where email = 'it-admin@yourcompany.com'), 'hr',
     (select id from public.profiles where email = 'chro@yourcompany.com'),
     'J. Smith, ticket HR-123', 'Former Administrator');
```

Rules:

- `new_role` is one of `employee, leader, pm, manager, hr, chro, ceo`.
- `new_manager_id` must be an active person with the role required for `new_role` **after** the
  mapping is applied (Employee / Team Leader / PM → Manager; Manager / HR → CHRO; CHRO → CEO);
  it must be `null` for `ceo`. 0009 rolls back if one is invalid.
- `reviewed_by` must name who approved the mapping.
- Map at least one account to `ceo` (or provision one with `operator_set_role` afterwards):
  the organisation needs an active CEO to approve the CHRO and to assign roles.
- Do not leave a CHRO without a CEO or Managers / HR without a CHRO if they have pending
  requests: those requests are flagged until an approver is assigned.

The table stays after migration as a record (`applied_at` set). Only the database owner can read
it.
