# Smart Time & Leave Assistant

A real, multi-user web app for timesheets, leave requests and approvals.
Built with the **Next.js 16 App Router** and **Supabase** for authentication and PostgreSQL.

## What works in this first version (stage 1)

| Area | What it does |
|---|---|
| Login | Email + password. Only people you create can sign in. |
| Roles | Exactly eight (update 0010): **Employee, Team Leader, Project Manager, Manager, HR, CHRO, CEO, System Administrator**. Each sees only their own menu and data. The old Leadership role is retired. The **System Administrator** manages accounts, roles, reporting lines, technical settings and the audit log, and has **no** business approval authority. |
| Timesheet | **Daily** timesheet. Several project/task entries per day, all fields required. Submit once per day; the database stamps the submission time. Entries can be edited for **30 minutes** after submitting, and never after the manager has decided. If the manager requests changes, the employee corrects that day and resubmits. **This week** tab shows scheduled hours, logged hours, leave and conflicts at a glance. The System Administrator may allow a bounded number of recent working days to be **back-dated** (default: today only). |
| Working schedule | A configurable working week (which days, start/break/end times) measured in exact minutes, used for hours worked, leave amounts, half-day values and availability. Individual employees can be given a different, effective-dated schedule. |
| Leave | Request leave (full or half day) from today onwards — past dates are refused, the Last Day can't be before the First Day, and a reason is required. Working-day count excludes weekends and holidays; balances are per calendar year and leave spanning a year boundary is **split across both years**. Overlap and balance checks (concurrency-safe). A team **clash preview** shows who else is off. A submitted request can be **edited for 30 minutes** after submission (it stays pending; the approver is told; the window closes at once when the approver decides). Leave requests are **never deleted** — drafts and pending requests are cancelled instead and kept in history. Approved leave is cancelled through a routed **cancellation request** (the employee asks; an approver decides). |
| Leave ↔ timesheet sync | Approved leave automatically creates system-managed absence records (no fake "leave" projects). Logging work on a day you are on leave for is caught as a **conflict**; existing work is never deleted, and an authorised approver resolves it. |
| Approvals | **Strict hierarchy, decided by the database** (update 0008). Employee, Team Leader, Project Manager → their assigned **Manager**. Manager, HR → their assigned **CHRO**. CHRO → their assigned **CEO**. The CEO and the System Administrator have no personal timesheets or leave. Applies to daily timesheets, leave, leave cancellations and work/leave conflicts. Only the one explicitly assigned approver can decide — no fallback, no HR route, no administrator override, no auto-approval. Nobody approves their own request. Approve, reject or request changes with a comment (confirmed in a dialog); the requester is notified. |
| History | **My Timesheet → History** and **My Leave → History** for every user (own records only). **Approval History** for approvers (people assigned to them) and HR / CHRO (organisation-wide, read-only) with search, filters (employee, department, role, project, type, status, dates, approver), sorting and pagination. Every decision is stored permanently with previous/new status, approver, role, comment and time — nobody can edit or delete it. |
| Notifications | In-app notifications for every step. |
| People | **System Administrator only**: create accounts, edit details, assign any of the eight roles (CEO and CHRO included), assign approvers (Reporting Hierarchy), activate / deactivate. HR and the CHRO get a read-only directory. The CEO has no account management. |
| Settings | **HR and the CHRO** (Policies & Holidays): yearly allowances, company holidays, per-employee schedule overrides. **System Administrator** (System Settings): company name, time zone, sign-up domain, the **company working schedule** and breaks, and the **timesheet back-dating** window. |
| Projects | Project managers create projects and **assign / unassign employees** to their own projects (HR and the CHRO: any project team; CEO: read-only). Assignment history is kept. Employees can only log time on active projects they are assigned to — checked in the database. Approved hours count toward each project's effort. |
| Dashboards | Separate sections for each role: personal work (everyone except the CEO and System Administrator), Manager team view, PM projects, HR overview, CHRO HR oversight + approvals, CEO leadership overview + CHRO approvals, System Administrator account and audit overview. Org-wide figures are totals only. |
| Audit log | The System Administrator sees a permanent, searchable record of important actions. Nobody can edit or delete it. |
| Leave assistant (update 0015) | Type a request in plain language ("off next Friday afternoon", "2 days after the PAY deadline"). Exact dates are shown and copied into the normal form; anything vague is asked, never guessed. Nothing is submitted until the person clicks Submit. |
| Reports & Exports (update 0015) | Role-specific reports: team approval history (approvers), payroll and leave balances (HR/CHRO; audited), own project effort (PM), organisation project effort (HR/CHRO), aggregate project effort (CEO), capacity (Manager/HR/CHRO), and audit export (Admin). |
| Reminders (update 0015) | Off by default. Daily in-app reminders, plus email (Resend) and Slack, for timesheets not submitted and approvals waiting too long. Never twice a day; Slack channels get counts, never names. |
| Team Week (update 0015) | Approvers see each assigned person's week — target, logged hours, timesheet status, leave, conflicts — and approve the ticked items together after review, each with the version shown. |
| Capacity (update 0015) | Forecast of available hours per person and week after approved leave, with pending leave as a risk; Manager team view; HR/CHRO organisation and project views; plan-vs-deadline check for HR project capacity. |

The rules (leave balance, overlaps, who can see what) are enforced **in the database**, so nobody can bypass them by editing the web page.

**Not in this version yet**: calendar view, utilisation charts, AI time suggestions from calendar / Jira / Git, Google/Outlook/Jira calendar integrations and a Slack/Teams chat bot (Slack is used for reminders only), "forgot password" page, project tasks. See **docs/UPDATE-0015.md** for what update 0015 added.

---

## 1. Set up (about 20 minutes)

Use **Node.js 22 or 24 LTS**, npm and a Supabase project.

### Step 1 — Create the database

1. In Supabase click **New project**. Choose a name, a strong database password (save it) and the region closest to your staff.
2. Open **SQL Editor → New query**.
3. Open `supabase/migrations/0001_schema.sql` from this folder, copy everything, paste it into the editor and click **Run**. It should say *Success*.
4. Do the same with `supabase/migrations/0002_security.sql`.
5. Run the remaining files in numeric order, from `0003_daily_timesheet_leave_workflow.sql` through `0027_project_manager_planning.sql`. Run `0008`, `0009`, `0010`, `0011`, `0012`, `0018`, `0019`, `0020`, `0021`, `0022`, `0023`, `0024`, `0025`, `0026` and `0027` as **separate runs** (0009 needs the role values that 0008 adds).

> **Upgrading an existing database?** Apply only the pending numbered migrations. If your database already has 0006, apply 0007. The corrected 0006 schedule backfill applies to installations that have yet to run 0006.
>
> **Adding Google Calendar suggestions (update 0019, optional)?** Follow **docs/UPDATE-0019-GOOGLE-CALENDAR.md** (it also explains the Google Cloud and Vercel setup for beginners): back up, optionally run the read-only `supabase/tests/verify_0019_supabase.sql`, apply only `0019_google_calendar_timesheet_suggestions.sql` (additive; stops if 0018 is missing or it is already applied), then add the four `GOOGLE_*` / `INTEGRATION_TOKEN_ENCRYPTION_KEY` variables and deploy. Rollback: `supabase/rollback/0019_rollback.sql` (deletes stored Google credentials, keeps suggestion records and every timesheet entry). Until real Google credentials are added the feature stays hidden and nothing changes for employees.

> **Adding Jira suggestions (update 0020, optional)?** Follow **docs/UPDATE-0020-JIRA.md**: back up, apply only `0020_jira_timesheet_suggestions.sql` and then `0021_jira_personal_data_reporting.sql` (additive; Atlassian personal data reporting), add `JIRA_OAUTH_CLIENT_ID` / `JIRA_OAUTH_CLIENT_SECRET` / `JIRA_OAUTH_REDIRECT_URI`, deploy. Rollback: `supabase/rollback/0020_rollback.sql`. Until the Atlassian credentials are added the Jira card shows "not configured" and nothing changes for employees.

> **Blocking approved leave in employees' Google Calendars (update 0022, optional)?** Follow **docs/UPDATE-0022-LEAVE-CALENDAR.md**: back up, apply only `0022_leave_calendar_sync.sql`, add the `calendar.events.owned` scope in the Google Cloud console, deploy. No new environment variable is needed. Rollback: `supabase/rollback/0022_rollback.sql`. Each employee switches the feature on themselves; until they do, nothing changes for them.

> **Half-day Google Calendar events after a schedule change (update 0024):** follow **docs/UPDATE-0024-LEAVE-CALENDAR-SCHEDULE.md**: back up, apply only `0024_leave_calendar_schedule_refresh.sql` (needs 0023; stops if already applied).
>
> **Security fix (update 0025, recommended for every installation):** closes anonymous access to database functions (before it, anyone holding the public key could read employee names and pending requests through `approval_routing_issues()`). Follow **docs/UPDATE-0025-CLOSE-ANONYMOUS-ACCESS.md**: back up, apply only `0025_close_anonymous_function_access.sql` (needs 0023; safe to run twice; may be run before or after 0024; no rollback on purpose). No app deploy is needed for it.
>
> **Workforce business rules (update 0032):** Apply `0032_enterprise_business_rules.sql` after 0031, then deploy this build. Future project plans are refreshed after approved work, approved/cancelled leave, schedules and holidays change; see `docs/UPDATE-0032-ENTERPRISE-BUSINESS-RULES.md`.

> **Automatic fixed-budget planning (update 0031):** Apply **0031_fixed_budget_auto_planning.sql** after 0030. See **docs/UPDATE-0031-FIXED-BUDGET-AUTOMATIC-PLANNING.md**.

> **Planned hours / capacity not updating?** Apply **0030_project_plan_reconciliation.sql** after 0029 and see **docs/UPDATE-0030-PROJECT-PLAN.md**.

> **Project creation error after update 0028?** Apply **0029_project_creation_returning.sql**. See **docs/UPDATE-0029-PROJECT-CREATION.md**.

> **Role workspaces (update 0028)?** Follow **docs/UPDATE-0028-ROLE-WORKSPACES.md** after applying 0027. The migration narrows raw profile and capacity access, preserves the approval hierarchy, and provides a CEO-only aggregate report.

> **Planning capacity, exporting payroll data or watching utilisation (update 0023)?** Follow **docs/UPDATE-0023-CAPACITY-REPORTS.md**: back up, apply only `0023_capacity_planning_reporting.sql`, deploy. No new environment variable and no new dependency. Rollback: `supabase/rollback/0023_rollback.sql`. Until a project manager plans some work, the capacity matrix simply shows everyone as having room.

> **Suggestion review fixes (update 0026):** follow **docs/UPDATE-0026-GOOGLE-SUGGESTIONS.md**. Apply only `0026_suggestion_review_guards.sql` after earlier updates, then deploy this source. Fixes draft-only acceptance, late imports after disconnect and review/setup feedback. Real Google-account manual retesting is still required.

> **Project Manager planning and effort reporting (update 0027):** Back up, apply only `0027_project_manager_planning.sql` after 0026, then deploy this source. See **docs/UPDATE-0027-PROJECT-MANAGER.md** for the business rules, evidence and manual checks. Future plans are ended on unassignment, archive or loss of time tracking; historical data is retained.

> **Google event shown as Personal:** see **docs/GOOGLE-PERSONAL-EVENT-FIX.md**. This source adds separate Free/missing-guest messages and an optional import of Busy events without visible guests for employee review. Deploy the source; no additional SQL is required after 0026.

> **Upgrading to update 0018 (leave assistant: schedule, per-year balances, milestones)?** Follow **docs/UPDATE-0018.md**: back up, optionally run the read-only `supabase/tests/verify_0018_supabase.sql`, apply only `0018_leave_assistant_calendar_milestones.sql` (additive; stops if 0014 is missing or it is already applied), then deploy this build. Rollback: `supabase/rollback/0018_rollback.sql` (keeps milestone rows).
>
> **Upgrading to update 0015?** Back up, run `0015_phase1_exports_reminders_capacity.sql` on its own, then deploy this build. It only adds functions, a log table and reminder settings (reminders stay off until a System Administrator turns them on). Details, environment variables and the daily job: **docs/UPDATE-0015.md**.
>
> **Upgrading to update 0012?** Follow **docs/UPDATE_0012_MIGRATION_GUIDE.md**: back up, run the read-only `supabase/tests/verify_0012_supabase.sql` preflight, rehearse on staging, apply only 0012, then deploy the 0012 app build straight away (historical schedule and holiday corrections now go through new database functions). 0012 stops, changing nothing, if 0011 is missing or 0012 is already applied. Results and open items: **docs/UPDATE_0012_QA_REPORT.md**.
>
> **Upgrading to update 0011?** Follow **docs/UPDATE-0011.md → §12 Deployment prerequisites**: back up, run the read-only `supabase/tests/verify_0011_supabase.sql` preflight, rehearse on staging, then apply only 0011 and deploy the 0011 app build at the same time (the leave and timesheet approval functions changed signature, so the 0010 app cannot approve after 0011). 0011 stops, changing nothing, if 0010 is missing or 0011 is already applied. It creates and promotes no account.
>
> **Upgrading to update 0010?** Follow **docs/UPDATE-0010.md → Deployment**. 0010 refuses to run (changing nothing) until 0009 is applied, and it promotes nobody: the System Administrator is provisioned afterwards.
>
> **Upgrading to update 0008 (seven roles)?** Do not just run 0008/0009. Follow **docs/UPDATE-0008.md → Deployment**: take a backup, run 0008, write the reviewed role mapping for every Leadership / Administrator account, then run 0009. 0009 refuses to run (and changes nothing) while any active Leadership / Administrator account has no reviewed mapping.

### Step 2 — Connect the app

1. In Supabase open **Project Settings → API**. Copy the **Project URL** and the **publishable key**.
2. In this folder, copy `.env.example` to `.env.local` and paste the two values in. For older projects with an `anon` key, use `NEXT_PUBLIC_SUPABASE_ANON_KEY` in place of `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`.
3. In a terminal inside this folder run:

```bash
npm ci
npm run dev
```

4. Open http://localhost:3000. You should see the sign-in page.

> The app itself only needs the public key. **To let the System Administrator create accounts in People Management**, set the server-only `SUPABASE_SERVICE_ROLE_KEY` (or `SUPABASE_SECRET_KEY`; the first takes precedence). Never use a `NEXT_PUBLIC_` prefix, never commit it. Then redeploy and use People Management → *Account-creation setup* → **Test setup with Supabase**. Vercel steps and troubleshooting: **docs/UPDATE_0012_ACCOUNT_CREATION.md**. Without the key, create accounts in Supabase → Authentication → Users and assign their role in the app.

### Step 3 — Provision the System Administrator (trusted operator step)

**Every new account starts as an Employee** — including the very first one, and including `admin@gmail.com`. Nobody becomes an administrator by signing up. The primary administrator is provisioned once by a trusted operator (full procedure: **docs/UPDATE-0010.md → Administrator provisioning**):

```bash
SUPABASE_URL=https://YOUR-PROJECT-ID.supabase.co SUPABASE_SERVICE_ROLE_KEY=... node scripts/provision-admin.mjs           # preflight, changes nothing
SUPABASE_URL=https://YOUR-PROJECT-ID.supabase.co SUPABASE_SERVICE_ROLE_KEY=... node scripts/provision-admin.mjs --apply   # create (password typed, hidden) + provision
```

or, without the script: create the user in **Authentication → Users → Add user** (Auto Confirm), then in the SQL Editor:

```sql
select * from public.admin_provisioning_preflight('admin@gmail.com');
select public.operator_provision_admin('admin@gmail.com', 'System Administrator', false, 'Initial setup — <who approved>');
```

No password is stored in the code, the migrations or this README.

### Step 4 — Set up the company

1. Sign in as the **System Administrator**. In **People Management** create (or find) the CEO, CHRO, Managers, HR and staff, and assign each person's **role**. In **Reporting Hierarchy** assign each person's **approver**: Employees, Team Leaders and Project Managers → an active **Manager**; Managers and HR → an active **CHRO**; the CHRO → an active **CEO**. Without a valid approver a person cannot submit.
2. In **System Settings**, set the company name, time zone, sign-up domain, working schedule and back-dating. For a schedule that ends at midnight, enter `24:00` as the day end.
3. As **HR or the CHRO**, in **Policies & Holidays**, set leave allowances, holidays and any individual schedules.
4. **Projects**: ask a Project Manager to create projects, then open each project and **assign** the employees who work on it. People can only log time on active projects they are assigned to (a project's own PM can always log time on it).

---

## 2. Put it on the internet (Vercel)

1. Put this folder in a GitHub repository (the `.gitignore` already keeps `.env.local` out).
2. On vercel.com choose **Add New → Project**, import the repository.
3. Under **Environment Variables** add the same two values as `.env.local`, plus any optional server values from `.env.example` (account creation, reminders: `CRON_SECRET`, `RESEND_API_KEY`, `REMINDER_FROM_EMAIL`, `SLACK_BOT_TOKEN` or `SLACK_WEBHOOK_URL`, `APP_URL`). `vercel.json` schedules the daily reminder job at 12:30 UTC (nominally 18:00 in Asia/Colombo); System Settings displays this fixed time in the company time zone. Configurable hours are available when the configured job runs hourly on a supported plan. See **docs/UPDATE-0015.md**.
4. Click **Deploy**.
5. In Supabase open **Authentication → URL Configuration** and set **Site URL** to your Vercel address (or your own domain).

## 3. Before real staff use it — checklist

- [ ] In Supabase **Authentication → Sign In / Providers**, switch **off** "Allow new users to sign up". Then only people you add can get in.
- [ ] Set **Allowed email domain** in Policies & Holidays (Organisation card) as a second lock.
- [ ] Set up a **custom email sender (SMTP)** under Authentication → SMTP. Supabase's built-in email is only for testing and is heavily limited.
- [ ] Turn on **backups**. Check your Supabase plan: automatic daily backups are part of the paid plans, so use a paid plan for real company data.
- [ ] Use a strong password for every System Administrator, CEO, CHRO and HR account.
- [ ] Try each role once with a test account (employee, team leader, PM, manager, HR, CHRO, CEO, System Administrator) and check that the menus and data look right.
- [ ] Decide who is allowed to see people's leave and hours, and tell staff. Managers see the people assigned to them, HR and the CHRO see everyone (and the organisation-wide approval history), the CEO sees organisation totals and the employee overview, the System Administrator sees accounts and the audit log (no leave or timesheet content), and Project Managers see hours logged on their own projects.
- [ ] Run `supabase/tests/verify_0011_supabase.sql` and fix every *review* row: each person needs a valid assigned approver, and at least one active CEO and one active System Administrator must exist.

## 4. How the code is organised

```
supabase/migrations/   database tables, rules and security (SQL)
src/proxy.ts           keeps people logged in and sends visitors to /login
src/app/(app)/         the pages (one folder per menu item), each with its actions.ts
src/app/(app)/_dashboard/  the role-based dashboard sections
src/lib/               helpers: dates, login, menus, types, approval routing / history filters
src/components/        app shell, design-system pieces, confirm dialog, approval table
supabase/tests/        role & permission test suite (local throwaway PostgreSQL only)
docs/UPDATE-0005.md    what changed in the role-routing / history / projects update
docs/UPDATE-0006.md    what changed in the schedule / sync / conflicts / cancellation update
docs/UPDATE-0008.md    seven-role hierarchy, approval routing, legacy migration and deployment steps
docs/UPDATE-0018.md    leave assistant: employee schedule, per-year balances, reversed ranges, project milestones
docs/UPDATE-0019-GOOGLE-CALENDAR.md  Google Calendar connection and smart timesheet suggestions (setup guide, privacy, tests, limits)
docs/UPDATE-0020-JIRA.md  Jira Cloud connection and smart timesheet suggestions (Atlassian setup, env vars, tests, limits)
docs/UPDATE-0022-LEAVE-CALENDAR.md  Approved leave blocked automatically in the employee's own Google Calendar (scopes, outbox, tests, limits)
docs/UPDATE-0023-CAPACITY-REPORTS.md  Capacity planning, HR & payroll exports and the leadership utilisation dashboard (rules, tests, limits)
docs/UPDATE-0024-LEAVE-CALENDAR-SCHEDULE.md  Half-day Google Calendar events follow schedule changes (STLA-M070)
docs/UPDATE-0025-CLOSE-ANONYMOUS-ACCESS.md  Security fix: anonymous callers can no longer run database functions except the calendar feed (what changed, how to check, tests)
docs/UPDATE-0010.md    System Administrator restored, CEO corrections, 30-minute pending-leave editing, no deletion
docs/UPDATE_0012_RELEASE_NOTES.md     update 0012: QA remediation, security hardening, stability
docs/UPDATE_0012_QA_REPORT.md         status of every update 0012 QA item, tests run, manual checks left
docs/UPDATE_0012_MIGRATION_GUIDE.md   deploying 0012, verification, rollback
docs/UPDATE_0012_CHANGE_SUMMARY.md    every file changed in update 0012
docs/UPDATE_0012_ENVIRONMENT_CONFIGURATION.md  environment variables (placeholders), account-creation key
docs/UPDATE_0012_ACCOUNT_CREATION.md  in-app account creation: root cause, Vercel setup, verification
docs/UPDATE-0011.md    QA, validation and business-logic hardening (release notes, deployment, recovery)
docs/UPDATE-0011-QA-REGISTER.md       status of every audit item
docs/UPDATE-0011-POLICY-DECISIONS.md  business rules awaiting a decision (not implemented)
docs/UPDATE-0011-TEST-RESULTS.md      actual test runs for update 0011
scripts/provision-admin.mjs  trusted-operator tool to provision the primary System Administrator
scripts/verify-account-creation.mjs  staging check of the account-creation key (live probe, optional temporary-user round trip)
```

Add future database changes as new numbered migrations. Apply `0007_atomic_leave_policies.sql` before saving leave policies with this app version. It saves the full policy form in one database transaction.

## 5. Troubleshooting

| Problem | What to do |
|---|---|
| "Database error creating new user" in Supabase | Check Supabase Auth and Postgres logs for the underlying trigger error. Verify the schema is installed and the email matches **Allowed email domain**, if set. |
| "Sign-in setup is incomplete" | In `.env.local`, use the Supabase project URL and the public key from the same project. Restart the app after changing the file. |
| "Confirm your email address" | Complete the verification email or check whether the user was auto-confirmed when created in Supabase. |
| "Your work account has no app profile" | In **Authentication → Users**, find the confirmed work account. In **Table Editor → profiles**, check for a row with its Auth UUID. An account created before the schema may need a trusted database operator to add the missing row using that UUID, email and full name. Assign the intended role and active status. |
| "This account has been deactivated" | Check the account status in **Table Editor → profiles** and the ban status in Supabase Auth. |
| "The app could not load your profile" or "could not load organisation settings" | Check the Supabase connection and apply any pending migrations in order. |
| An employee says "Not enough annual leave" | Their balance for that calendar year is used up. HR can raise the allowance in Policies & Holidays. |
| A Manager sees no approvals | The requester is not assigned to that Manager on the People page. Only the assigned approver sees and decides a request. |
| "You do not have an assigned Manager / CHRO / CEO…" | The System Administrator assigns a valid approver on the Reporting Hierarchy page: Manager for Employees, Team Leaders and PMs; CHRO for Managers and HR; CEO for the CHRO. |
| "A … must be assigned to an active …" when saving People | The chosen approver has the wrong role or is inactive. Pick a person with the required role. |
| "Your account still has a role that is no longer used" | The profile still has the retired Leadership role. Apply update 0008 with a reviewed mapping (docs/UPDATE-0008.md). |
| "You are not assigned to this project" | Ask the project manager (or HR) to add you to the project team on the Projects page. |
| HR cannot approve requests | Working as designed (update 0008): HR keeps HR operations but approves nothing. Each request is decided only by the requester's assigned Manager, CHRO or CEO. |
| The CEO / System Administrator has no My Timesheet / My Leave | Working as designed: neither role has personal requests. |
| "The 30-minute editing window for this leave request has closed" | Working as designed (update 0010). A pending request can be edited only for 30 minutes after it was sent; it can still be cancelled. |
| There is no Delete button on leave requests | Working as designed (update 0010): leave requests are permanent records. Use **Cancel**; the request is kept as cancelled. |
| "At least one active System Administrator must remain" | Assign another System Administrator before demoting or deactivating the last one. |
| "The 30-minute editing period has ended" | Working as designed. Ask the manager to use **Request changes** on that day; the employee can then correct and resubmit it. |
| "Time can only be logged for today, or a recent working day…" | Back-dating is off (today only) or the chosen day is outside the window / not a working day / already reviewed. The System Administrator sets the window in **System Settings → Default working schedule**. |
| "…overlaps approved leave" when logging time | You are on approved leave for that session. Log work outside the leave session, or ask your approver to cancel the leave first. |
| An employee wants to cancel approved leave | They open **My Leave**, use **Request cancellation** on the (future) approved request; their approver approves it under **Approvals → Cancellations**. The balance is released only when approved. |
| "This leave request was edited by the requester after you opened it" / "This timesheet was changed by the employee after you opened it" | Working as designed (update 0011). Reload Approvals and review the current version before deciding. |
| "This timesheet has work that overlaps approved leave…" when approving | Resolve the work/leave conflict first (Approvals → Conflicts): the employee corrects the entry, or the approver accepts it as an exception. |
| "The working days for this request changed after it was submitted…" when approving leave | A schedule or holiday changed since the request was sent. Request changes so the employee resubmits; the days are recalculated. |
| A save says a text is too long | Nothing is cut off any more (update 0011). Shorten the text to the limit shown and save again. |
| A "work/leave conflict" appears | Someone logged work on a day they also have approved leave. An authorised approver resolves it under **Approvals → Conflicts**; no time entry or leave is deleted. |

## 6. Checking the database and running the tests

**Check that a migration is installed (safe, read-only):** in Supabase open **SQL Editor → New query**, paste all of `supabase/tests/verify_0005_supabase.sql` (or `verify_0006_supabase.sql` for the schedule / sync / conflict update, `verify_0008_supabase.sql` for the seven-role hierarchy, `verify_0010_supabase.sql` for the eight-role schema, `verify_0011_supabase.sql` for update 0011, or `verify_0012_supabase.sql` for update 0012 — both also work before their update as a preflight) and click **Run**. Every row should show `ok = true`; the *info* rows list things to act on (for example, people without an active line manager, or open work/leave conflicts).

> The other files in `supabase/tests/` (`00_…` to `92_…`) are **local test files**. They use `psql` commands and create fake users, so they must never be run in the Supabase SQL Editor. Each one stops itself if it detects a Supabase database.

**Permission tests (optional, for developers):**

`supabase/tests/` checks role permissions, the approval hierarchy (including the legacy-account and pending-request migration and fresh installs at the 0009, 0010, 0011 and 0012 stages), the System Administrator and CEO permissions, pending-leave editing and deletion rules, two-session concurrency, working schedules, back-dating, leave and timesheet sync, cancellation, balances, availability and atomic policy saves, the update 0011 validation, revision-checked approval, leave snapshot, dashboard and privacy rules, and the update 0012 project-creation, historical-correction, holiday, leave-policy audit and permission-isolation checks (plus a 0012 rollback round trip). Run it against a **local PostgreSQL 15+** server with a role that can create test databases:

```bash
PGHOST=localhost PGPORT=5432 PGUSER=postgres ./supabase/tests/run_local_tests.sh
```

The runner creates a temporary database, reports each check and exits with an error if an assertion fails.

Run `npm run typecheck` and `npm run build` to check the Next.js app.

**Application tests (TypeScript, no database needed):** `npm test` runs all unit tests (leave assistant, CSV, Jira, capacity, Google Calendar OAuth / import / suggestion engine with mocked Google, …); `npm run typecheck` checks types.

### Project Manager workspace UI
See [Project Manager workspace — usability update](docs/PROJECT-MANAGER-UI.md) for the updated navigation, project screens, role-safe workflows, verification screenshots and deployment notes. Database migration 0027 remains required; this UI update adds no migration.
