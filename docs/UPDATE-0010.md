# UPDATE 0010 — System Administrator restored, CEO corrections, 30-minute pending-leave editing, no leave deletion

Migration: `supabase/migrations/0010_restore_admin_and_leave_editing.sql` (runs after 0001–0009; never edits them).
Baseline: the uploaded `smart-time-leave-update-0008.zip` (migrations up to 0009).

This update supersedes the 0008/0009 decision to retire the administrator and give administrative permissions to the CEO.

---

## 1. What was implemented

| # | Requirement | Where |
|---|---|---|
| 1–2 | System Administrator restored (`admin`, the existing enum value). Exactly eight active roles; only `leadership` stays retired | 0010 §1–2, `src/lib/types.ts` |
| 3 | Business approval hierarchy unchanged (0009 functions kept; only messages updated) | 0010 §7 |
| 4–6 | Role assignment, reporting assignment, activation and account details: **System Administrator only**, including assigning or removing CEO and CHRO | 0010 §4, §12; People Management |
| 7 | Secure provisioning of `admin@gmail.com` (real Supabase Auth account, no stored password) | 0010 §3, §6; `scripts/provision-admin.mjs` |
| 8 | System Administrator dashboard (real database values only) | `_dashboard/AdminSection.tsx` |
| 9–11 | People Management, Roles & Permissions, Reporting Hierarchy | `people/page.tsx`, `people/roles`, `people/hierarchy`, `PersonForm.tsx` |
| 12 | Audit log moved from CEO to System Administrator; append-only for everyone | 0010 §5, §12; `audit/page.tsx` |
| 13 | Technical settings moved from CHRO to System Administrator; HR policies stay with HR/CHRO | 0010 §12; `settings/*` |
| 14–15 | No personal timesheet or leave for CEO and System Administrator | 0010 §2, §8; `auth.ts`, `nav.ts` |
| 16 | 30-minute editing window for submitted, pending leave | 0010 §9; `leave/*` |
| 17 | Leave request Delete removed from the UI, the API and the database | 0010 §10; `leave/*` |
| 18 | RLS, Server Actions, navigation updated | see §9 |
| 19 | Regression + permission + concurrency tests | `supabase/tests/80_…`, `81_…`, `82_…` |
| 20 | Documentation, verification script, release archive | this file, README, `verify_0010_supabase.sql` |

Nothing outside this scope was added.

## 2. The eight roles

| Display name | Identifier | Personal timesheet & leave | Approver of their requests |
|---|---|---|---|
| Employee | `employee` | Yes | Assigned Manager |
| Team Leader | `leader` | Yes | Assigned Manager |
| Project Manager | `pm` | Yes | Assigned Manager |
| Manager | `manager` | Yes | Assigned CHRO |
| Human Resources | `hr` | Yes | Assigned CHRO |
| Chief Human Resources Officer | `chro` | Yes | Assigned CEO |
| Chief Executive Officer | `ceo` | No | Not applicable |
| System Administrator | `admin` | No | Not applicable |

`leadership` is still in the enum for old history rows. No profile can hold it (`profiles_retired_roles_chk`), and it grants nothing.

## 3. Approval hierarchy (unchanged from 0009)

```
                    CEO
                     ^
                    CHRO
                     ^
           +---------+---------+
        Manager                HR
           ^
    +------+---------+
 Employee  Team      Project
           Leader    Manager

 SYSTEM ADMINISTRATOR — technical administration only, outside the hierarchy.
```

* A Manager decides only for their assigned Employees, Team Leaders and PMs. A CHRO decides only for their assigned Managers and HR. A CEO decides only for their assigned CHRO.
* HR, Team Leaders, PMs and the System Administrator decide nothing. Nobody decides their own requests.
* There are no fallbacks, multi-stage approvals, delegation, escalation or auto-approval.
* The same rule (`can_decide_request`) covers leave, timesheets, leave cancellations and work/leave conflicts.
* An administrator can never be an approver: `profiles_validate_hierarchy` refuses `manager_id` pointing at an admin.

## 4. Permissions

| Permission | Emp | Leader | PM | Mgr | HR | CHRO | CEO | Admin |
|---|---|---|---|---|---|---|---|---|
| Personal timesheet / leave | Yes | Yes | Yes | Yes | Yes | Yes | No | No |
| Approve Employee / Leader / PM (assigned) | – | – | – | Yes | – | – | – | – |
| Approve Manager / HR (assigned) | – | – | – | – | – | Yes | – | – |
| Approve CHRO (assigned) | – | – | – | – | – | – | Yes | – |
| Account creation, role assignment, reporting assignments, activation | – | – | – | – | – | – | – | Yes |
| Technical settings, system audit log | – | – | – | – | – | – | – | Yes |
| Leave policies, holidays, employee schedules | – | – | – | – | Yes | Yes | – | – |
| Approve own request | – | – | – | – | – | – | – | – |

### CEO corrections (removed in 0010)

The CEO can no longer:

* change roles
* edit other people's profiles, approvers or active status (`guard_profile_update`, `profiles_update` RLS)
* read the system audit log (`audit_read`)
* read the routing-issues report (`approval_routing_issues`)

The CEO keeps:

* the executive dashboard, `org_overview` and `leave_sync_report`
* the employee overview and projects (read-only)
* approval of assigned CHRO requests, approval history and notifications

### System Administrator

The System Administrator:

* manages every account other than their own. On their own account they can change only their name, so the last admin cannot lock themselves out.
* is protected by a last-active-admin rule: demotion, deactivation or deletion of the last active admin is refused.
* is protected against concurrent demotions: they are serialised with an advisory lock, so two admins deactivating each other at the same time cannot remove every admin. This is proven in `82_concurrency_0010.sh`.
* has no approvals, no Approvals or Approval History pages (direct URLs redirect), no personal timesheet or leave, and no HR policy authority.

### HR and the CHRO

HR and the CHRO keep:

* a **read-only** People Directory
* HR operations: leave policies, holidays, employee schedules, the organisation-wide read-only approval history, and the routing-issues view

They can no longer change other people's details, roles, approvers or active status. The CHRO no longer edits technical organisation settings.

## 5. Administrator provisioning (`admin@gmail.com`)

Principles:

* The administrator is a real Supabase Auth account with a linked profile that has the same user id.
* No password exists in the code, the migrations, the README or the environment example.
* Signing up with `admin@gmail.com` grants nothing. Every sign-up is an Employee, and user metadata can only set the display name.
* Admin rights are granted only by an explicit operator call, `public.operator_provision_admin(...)`. It is executable only from the SQL editor or the server-side service role, never by app users.
* If the account already exists, its user id and password are kept. If it has history (records, a non-Employee role or an approver), the operator must confirm with `p_confirm_existing => true`. If it has unresolved personal requests, provisioning is refused.
* **Allowed-email-domain conflict:** if sign-ups are restricted to, say, `@mycompany.com`, the operator grants a **single-use, expiring** exception for that one address (`operator_allow_signup`, at most 24 hours). Ordinary sign-up restrictions are unchanged.

### Option A — operator script (recommended)

Run it on your own machine. The service-role key is read from the environment only.

```bash
export SUPABASE_URL=https://YOUR-PROJECT-ID.supabase.co
export SUPABASE_SERVICE_ROLE_KEY=...            # never commit, never NEXT_PUBLIC_
node scripts/provision-admin.mjs                 # preflight report, changes nothing
node scripts/provision-admin.mjs --apply --note "Approved by <name>, ticket <id>"
```

With `--apply`, the script:

1. Asks you to type the project host to confirm.
2. If the Auth account does not exist, grants the domain exception when needed (15 minutes) and creates the account with a password you type twice. The password is hidden and never stored or logged.
3. Provisions the administrator and prints the preflight again.

If the account already exists with history, add `--confirm-existing` after you have verified it belongs to the intended person.

### Option B — Supabase dashboard + SQL editor

```sql
select * from public.admin_provisioning_preflight('admin@gmail.com');
-- only if the preflight reports a domain conflict:
select public.operator_allow_signup('admin@gmail.com', 'Primary System Administrator — approved by <name>', interval '30 minutes');
```

Then create the account in **Authentication → Users → Add user → Create new user**, set a strong password and tick **Auto Confirm**. Then run:

```sql
select public.operator_provision_admin('admin@gmail.com', 'System Administrator', false, 'Initial setup — <ticket>');
select * from public.admin_provisioning_preflight('admin@gmail.com');
```

> **Status in this delivery:** no live Supabase project was available or changed. The account has **not** been created anywhere. The full provisioning path (domain exception → Auth account → provisioning → audit) was exercised only against the local test database.

## 6. Database migration

### Upgrade from a populated 0009 database (normal case)

1. Take a backup (Supabase → Database → Backups, or `pg_dump`).
2. Run `supabase/tests/verify_0008_supabase.sql` and confirm 0009 is in place.
3. Run `0010_restore_admin_and_leave_editing.sql` as one SQL-editor run. It is a single transaction: if anything fails, nothing changes. If 0009 is missing, it stops and changes nothing.
4. Provision the administrator (§5).
5. Optional: set the server-only `SUPABASE_SERVICE_ROLE_KEY` in the hosting environment (for example Vercel → Environment Variables, **not** `NEXT_PUBLIC_…`) to enable in-app account creation.
6. Deploy the application. Deploy **after** the migration: the new app calls `is_active_admin()` and the four-argument `decide_leave`.
7. Run `supabase/tests/verify_0010_supabase.sql`. Every row should be `ok = true`, and the `review` rows list people still needing an approver.

What the migration does to data:

* It changes **no roles**. Nobody is promoted to admin, and existing CEOs are not demoted.
* Accounts that 0009 mapped away from the old Administrator role keep their 0009 role. If one of them should be an admin again, the System Administrator assigns it in People Management (audited).
* It adds `leave_requests.edit_until` and backfills it as `last_submitted_at + 30 min`. Existing pending requests are therefore already outside their window, so nothing becomes editable retroactively.

### Fresh installation

Run 0001 … 0010 in order (0008, 0009 and 0010 as separate runs), then provision the administrator. The administrator then assigns the CEO, CHRO and everyone else in the app. No further operator step is needed: `operator_set_role` still exists for emergencies.

### Environments still on 0007 (staged deployment)

1. Follow **docs/UPDATE-0008.md → Deployment**: run 0008, write the reviewed account mapping (the 0009 requirement is unchanged), then run 0009.
2. Then follow the upgrade steps above for 0010.

The 0008/0009 mapping only accepts the seven 0009 roles. Map former administrators to an interim role there, and restore admin rights through §5 or the admin UI after 0010.

## 7. Pending-leave editing rules

A pending request can be edited only when **all** of these hold. They are checked in the database by `leave_request_editable()` (used in the `lr_update` RLS policy) and again inside `leave_before_write()`:

* you own it
* your account is active
* your role has a personal workflow (not CEO or admin)
* the status is `pending`
* it has not been decided
* `clock_timestamp() < edit_until`

How the window behaves:

* **Deadline.** `edit_until = last_submitted_at + 30 minutes`, written by the database on every genuine submission or resubmission. App users have no column privilege on `edit_until`, `submitted_at` or `last_submitted_at`, and the trigger forces them anyway, so they cannot be forged.
* **Ordinary edits** keep the request pending. They keep the same id, history, `submitted_at`, `last_submitted_at` and deadline. Saving never restarts the window.
* **At exactly 30 minutes** editing is refused, because the comparison is strict.
* **Approve or reject** closes the window immediately. Cancelled, approved and rejected requests are closed to their owner, and the trigger refuses content changes even if RLS were bypassed.
* **Request changes → resubmit** still works. A genuine resubmission opens a new 30-minute window.
* **Pending → draft** is refused, so a request cannot be turned back into a draft to dodge the deadline.
* **Editable fields:** leave type, first day, last day, full or half day, AM/PM, and reason. Ownership, route, approver, decision, timestamps, days and history are not editable.

Revalidation on every edit:

* reason required, no past dates, valid date range
* working days and holidays, half-day single-day rule
* balance excludes the request itself, so nothing is reserved twice
* cross-year split
* overlap with pending and approved leave, including half-day session changes, which the 0009 trigger did not recheck
* the assigned approver must still be valid

Concurrency:

* The edit holds the row lock, then a per-person advisory lock, then the per-type lock that `decide_leave` uses. The deadline is checked on the locked row with real time, after any wait.
* If an approval finishes first, the edit updates 0 rows.
* If an edit finishes first, a decision made on the stale screen is refused: the Approvals page sends what the approver saw (type, dates, session and an md5 of the reason) as `p_expected`.

Events on each edit:

* a leave-history entry `Edited` that lists the changed fields (the reason text is not copied)
* a notification to the **assigned approver only**
* an audit entry `Leave request edited`, also without the reason text

In the UI, a pending row shows **Editing time remaining: mm:ss** and an **Edit Request** button, or **Editing window closed**. The edit form shows **Save changes** only (no Save as draft), and saving is disabled when the countdown ends. An expired or unauthorised `?edit=` link shows a clear message.

Timesheet editing rules are unchanged.

## 8. Deletion removed, cancellation preserved

What is removed:

* The leave **Delete** button and the `deleteDraft` Server Action are gone.
* The `lr_delete` policy is dropped, and DELETE/TRUNCATE are revoked from `anon` and `authenticated`.
* The `leave_00_no_delete` trigger refuses every delete, including deletes by the System Administrator and service-role or operator deletes.

What stays:

* **Cancel** is unchanged and non-destructive. It now also handles abandoned drafts: the record and its history are kept with status `cancelled`.
* Approved leave is still cancelled only through the routed cancellation request, decided by the assigned approver.

## 9. Changed files

**Database**
- `supabase/migrations/0010_restore_admin_and_leave_editing.sql` (new)

**Types, auth, navigation**
- `src/lib/types.ts`: eight roles, labels, `isExemptRole`, `edit_until`, `LEAVE_EDIT_WINDOW_MIN`
- `src/lib/auth.ts`: `isAdmin`, `requireAdmin()` (re-checks `is_active_admin()` in the database)
- `src/lib/nav.ts`: administrator menu; CEO loses People and Audit; HR/CHRO get People Directory
- `src/lib/routing.ts`, `src/lib/sign-in.ts`: messages point to the System Administrator
- `src/lib/supabase/admin.ts` (new): server-only privileged Auth client, which exposes only `auth.admin`
- `src/components/AppShell.tsx`, `src/app/globals.css`: Sign Out item in the menu, centred cells

**Administrator**
- `src/app/(app)/page.tsx`, `src/app/(app)/_dashboard/AdminSection.tsx` (new)
- `src/app/(app)/people/page.tsx`, `people/actions.ts`, `people/PersonForm.tsx` (new), `people/shared.tsx` (new), `people/roles/page.tsx` (new), `people/hierarchy/page.tsx` (new)
- `src/app/(app)/settings/page.tsx`, `settings/actions.ts`
- `src/app/(app)/audit/page.tsx`
- `src/app/(app)/profile/page.tsx` (new, "My Profile")

**Leave and approvals**
- `src/app/(app)/leave/page.tsx`, `leave/actions.ts`, `leave/LeaveForm.tsx`, `leave/LeaveHistory.tsx`
- `src/app/(app)/approvals/page.tsx`, `approvals/actions.ts`: stale-decision protection

**Small consistency fixes**
- `team/page.tsx`: CEO and admin excluded from availability
- `projects/[id]/page.tsx`: CEO and admin cannot be project members
- `timesheet/page.tsx`, `timesheet/Countdown.tsx`, `login/page.tsx`: wording

**Tests and operations**
- `supabase/tests/80_update_0010_admin_leave_tests.sql`, `81_fresh_install_0010_tests.sql`, `82_concurrency_0010.sh`, `verify_0010_supabase.sql` (new)
- `supabase/tests/run_local_tests.sh`
- `scripts/provision-admin.mjs` (new)
- `.env.local.example`, `.gitignore`, `README.md`, this file

Migrations 0001–0009 and test files 00–71 are **unchanged**.

## 10. Security changes

* Every account-management mutation is guarded at three levels:
  * Server Action (`requireAdmin`)
  * RLS (`profiles_update`: own row or admin)
  * trigger (`guard_profile_update`, `profiles_validate_hierarchy`)
* Inactive accounts are not members, so an inactive admin can do nothing.
* Nobody can change their own role, approver or status.
* The service-role key is used only server-side, only for `auth.admin.createUser` / `deleteUser`, and only after the database confirms an active admin. Profile changes then run under the admin's own session, so RLS, triggers and the audit trail all apply.
* A partially created account is removed again if its setup fails.
* The key never has a `NEXT_PUBLIC_` prefix, and the public-key client configuration is unchanged.
* The audit log is append-only:
  * no INSERT/UPDATE/DELETE/TRUNCATE privilege for app roles
  * an immutability trigger for everyone
  * administrative events record actor, target, action, previous value, new value and time
  * no passwords, keys, tokens or leave reasons are recorded
* New SECURITY DEFINER functions pin `search_path = ''` and validate the caller.
* New functions are revoked from `PUBLIC`/`anon` explicitly: PostgreSQL's global PUBLIC grant cannot be removed by a per-schema default. This gap was found by the test suite and fixed.
* Operator functions are executable only by the SQL editor or `service_role`.
* Converting someone with unresolved personal requests to CEO or admin is refused until those requests are resolved. Historical records are kept.

## 11. Testing results (actually executed)

Environment: local throwaway PostgreSQL 16.15 with the Supabase stub, run through `supabase/tests/run_local_tests.sh`. The runner refuses non-local hosts.

| Suite | Stage | Result |
|---|---|---|
| `40_role_tests.sql` | 0005 baseline | **132 passed, 0 failed** |
| `50_update_0006_tests.sql` | 0006 | **81 passed, 0 failed** |
| `60_leave_policy_tests.sql` | 0007 | **4 passed, 0 failed** |
| `70_approval_hierarchy_tests.sql` | 0009 (historical expectations kept) | **275 passed, 0 failed** |
| `80_update_0010_admin_leave_tests.sql` | 0010 on the populated 0009 database | **217 passed, 0 failed** |
| `82_concurrency_0010.sh` | 0010, two live sessions | **3 passed, 0 failed** |
| `71_fresh_install_tests.sql` | fresh 0001–0009 | **20 passed, 0 failed** |
| `81_fresh_install_0010_tests.sql` | fresh 0001–0010 | **18 passed, 0 failed** |
| `verify_0010_supabase.sql` | fresh 0001–0010 + provisioned admin | **51 of 51 rows ok** |

Coverage of the requested checks:

* **1–68, 70–73:** database assertions in `80_…`. Names carry the requirement number, for example `51 At exactly the deadline editing is refused`.
* **67:** also tested with two concurrent sessions in `82_…`.
* **5 (account creation):** the authorised path is tested at the database level: the Auth user is created as the service role, then the admin assigns role and approver under RLS and the creation is audited. The Server Action's call to Supabase's Auth admin API was **not** executed (no live project).
* **69 (Delete buttons removed):** checked statically. No `deleteDraft`, `Delete draft` or delete button remains in `src/`.

**Not executed in this environment.** The workspace has no network access, so packages could not be installed:

* `npm ci`, `npm run typecheck` and `npm run build`: **not run**.
* As a substitute, `tsc` 7 (strict) was run against the app source with minimal stub declarations for React, Next.js and Supabase. Every file changed in this update passes. The six remaining diagnostics are in `src/lib/supabase/server.ts` and `proxy.ts`, which were not changed; they appear only because the stubbed client is untyped.
* This does **not** validate against the real library types. Run `npm ci && npm run typecheck && npm run build` before deploying.
* Browser tests of navigation and protected routes for the eight roles: **not run**. Route guards are in code (`requireAdmin`, `requireRole`, `requirePersonalWorkflow`, `requireApprover`) and enforced again by RLS.

## 12. Known limitations

* **In-app account creation:**
  * It needs the optional server-only `SUPABASE_SERVICE_ROLE_KEY`. Without it, People Management explains how to create the account in the Supabase dashboard; role assignment still works in the app.
  * It uses an initial password typed by the administrator. The app still has no "forgot / change password" page (unchanged from earlier releases), so password resets happen in the Supabase dashboard.
* **Stale-decision protection** applies when the decision includes `p_expected`, as the Approvals page always does. A direct API caller who omits it is still limited to being the assigned approver of a pending request.
* **People Management** lists at most 500 accounts per search. Audit-log date filters use UTC days.
* **Deleting an Auth user** who has leave records or approval history is refused by the database (permanent records). Deactivate the account instead.
* **The CEO's employee overview** no longer lists the CEO and System Administrator. Neither role has availability data.

## 13. Production prerequisites

* Supabase project on 0009, with a backup taken before 0010.
* A trusted operator with SQL-editor access, or the service-role key on their own machine, to provision the administrator.
* `NEXT_PUBLIC_SUPABASE_URL` and the publishable / anon key configured as before. Optionally, the server-only `SUPABASE_SERVICE_ROLE_KEY`.
* `npm ci && npm run typecheck && npm run build` succeeding in CI or locally (not possible in this delivery environment).
* After deployment: `verify_0010_supabase.sql` all `ok`, and a smoke test with one account per role.
