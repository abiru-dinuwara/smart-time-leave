# Smart Time & Leave Assistant

A real, multi-user web app for timesheets, leave requests and approvals.
Built with the **Next.js 16 App Router** and **Supabase** for authentication and PostgreSQL.

## What works in this first version (stage 1)

| Area | What it does |
|---|---|
| Login | Email + password. Only people you create can sign in. |
| Roles | Employee, Manager, Project Manager, HR, Leadership, Administrator. Each sees only their own menu and data. |
| Timesheet | **Daily** timesheet. Several project/task entries per day, all fields required. Submit once per day; the database stamps the submission time. Entries can be edited for **30 minutes** after submitting, and never after the manager has decided. If the manager requests changes, the employee corrects that day and resubmits. **This week** tab shows scheduled hours, logged hours, leave and conflicts at a glance. Admins may allow a bounded number of recent working days to be **back-dated** (default: today only). |
| Working schedule | A configurable working week (which days, start/break/end times) measured in exact minutes, used for hours worked, leave amounts, half-day values and availability. Individual employees can be given a different, effective-dated schedule. |
| Leave | Request leave (full or half day) from today onwards — past dates are refused, the Last Day can't be before the First Day, and a reason is required. Working-day count excludes weekends and holidays; balances are per calendar year and leave spanning a year boundary is **split across both years**. Overlap and balance checks (concurrency-safe). A team **clash preview** shows who else is off. Approved leave is cancelled through a routed **cancellation request** (the employee asks; an approver decides). |
| Leave ↔ timesheet sync | Approved leave automatically creates system-managed absence records (no fake "leave" projects). Logging work on a day you are on leave for is caught as a **conflict**; existing work is never deleted, and an authorised approver resolves it. |
| Approvals | **Role-based routing, decided by the database.** Employees (and HR / admin users) → their **line manager**. Managers, Project Managers and Leadership → **HR**. Applies to both daily timesheets and leave. Nobody can approve their own request, and there is no HR fallback for employees: without an active line manager they cannot submit. Approve, reject or request changes with a comment (confirmed in a dialog); the requester is notified. |
| History | **My Timesheet → History** and **My Leave → History** for every user (own records only). **Approval History** for line managers (their direct reports) and HR (organisation-wide) with search, filters (employee, department, role, project, type, status, dates, approver), sorting and pagination. Every decision is stored permanently with previous/new status, approver, role, comment and time — nobody can edit or delete it. |
| Notifications | In-app notifications for every step. |
| People | Administrator / HR set role, manager, department, and deactivate accounts. |
| Policies & Holidays | HR sets yearly allowances and company holidays. Administrator sets company name, time zone, sign-up domain, the **company working schedule** and the **timesheet back-dating** window. HR/admin set per-employee schedule overrides. |
| Projects | Project managers create projects and **assign / unassign employees** to their own projects (HR and administrators: any project; leadership: read-only). Assignment history is kept. Employees can only log time on active projects they are assigned to — checked in the database. Approved hours count toward each project's effort. |
| Dashboards | Separate sections for employees, line managers, project managers, HR and leadership/administrators. Org-wide figures are totals only. |
| Audit log | Administrators see a permanent record of important actions. |

The rules (leave balance, overlaps, who can see what) are enforced **in the database**, so nobody can bypass them by editing the web page.

**Not in this version yet** (planned for stage 2): calendar view, reports and utilisation charts, CSV / payroll export, the AI leave assistant and AI time suggestions, Google/Outlook/Jira/Slack integrations, inviting people from inside the app, "forgot password" page, project tasks and members.

---

## 1. Set up (about 20 minutes)

Use **Node.js 22 or 24 LTS**, npm and a Supabase project.

### Step 1 — Create the database

1. In Supabase click **New project**. Choose a name, a strong database password (save it) and the region closest to your staff.
2. Open **SQL Editor → New query**.
3. Open `supabase/migrations/0001_schema.sql` from this folder, copy everything, paste it into the editor and click **Run**. It should say *Success*.
4. Do the same with `supabase/migrations/0002_security.sql`.
5. Run the remaining files in numeric order, from `0003_daily_timesheet_leave_workflow.sql` through `0007_atomic_leave_policies.sql`.

> **Upgrading an existing database?** Apply only the pending numbered migrations. If your database already has 0006, apply 0007. The corrected 0006 schedule backfill applies to installations that have yet to run 0006.

### Step 2 — Connect the app

1. In Supabase open **Project Settings → API**. Copy the **Project URL** and the **publishable key**.
2. In this folder, copy `.env.local.example` to `.env.local` and paste the two values in. For older projects with an `anon` key, use `NEXT_PUBLIC_SUPABASE_ANON_KEY` in place of `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`.
3. In a terminal inside this folder run:

```bash
npm ci
npm run dev
```

4. Open http://localhost:3000. You should see the sign-in page.

> Never put the `service_role` / secret key in this app or in `.env.local`. It is not needed.

### Step 3 — Create the first administrator

1. In Supabase open **Authentication → Users → Add user → Create new user**. Enter your work email and a password, and tick **Auto Confirm User**.
2. Sign in at http://localhost:3000.

**The very first person created becomes the System Administrator automatically.** Everyone created after that starts as an Employee.

### Step 4 — Set up the company (as administrator)

1. In **Policies & Holidays**, set your company name, working schedule, time zone, leave allowances and holidays. For a schedule that ends at midnight, enter `24:00` as the day end.
2. Create accounts for your staff the same way as in step 3 (Authentication → Users).
3. **People**: for each person set their **line manager** and **role**. Employees, HR and administrators need an active line manager to submit timesheets and leave (the People page lists anyone missing one). Managers, Project Managers and Leadership are approved by HR, so make sure at least one person has the **HR** role.
4. **Projects**: ask a Project Manager to create projects (or create them yourself), then open each project and **assign** the employees who work on it. People can only log time on active projects they are assigned to (a project's own PM can always log time on it).

---

## 2. Put it on the internet (Vercel)

1. Put this folder in a GitHub repository (the `.gitignore` already keeps `.env.local` out).
2. On vercel.com choose **Add New → Project**, import the repository.
3. Under **Environment Variables** add the same two values as `.env.local`.
4. Click **Deploy**.
5. In Supabase open **Authentication → URL Configuration** and set **Site URL** to your Vercel address (or your own domain).

## 3. Before real staff use it — checklist

- [ ] In Supabase **Authentication → Sign In / Providers**, switch **off** "Allow new users to sign up". Then only people you add can get in.
- [ ] Set **Allowed email domain** in Policies & Holidays (Organisation card) as a second lock.
- [ ] Set up a **custom email sender (SMTP)** under Authentication → SMTP. Supabase's built-in email is only for testing and is heavily limited.
- [ ] Turn on **backups**. Check your Supabase plan: automatic daily backups are part of the paid plans, so use a paid plan for real company data.
- [ ] Use a strong password for every administrator account.
- [ ] Try each role once with a test account (employee, manager, HR) and check that the menus and data look right.
- [ ] Decide who is allowed to see people's leave and hours, and tell staff. Managers see their direct reports, HR sees everyone (and the organisation-wide approval history), Leadership sees totals and the employee overview, and Project Managers see hours logged on their own projects.
- [ ] Check that every employee has an active line manager and that at least one active HR user exists (otherwise managers, PMs and leadership cannot submit).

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
```

Add future database changes as new numbered migrations. Apply `0007_atomic_leave_policies.sql` before saving leave policies with this app version. It saves the full policy form in one database transaction.

## 5. Troubleshooting

| Problem | What to do |
|---|---|
| "Database error creating new user" in Supabase | Check Supabase Auth and Postgres logs for the underlying trigger error. Verify the schema is installed and the email matches **Allowed email domain**, if set. |
| "Sign-in setup is incomplete" | In `.env.local`, use the Supabase project URL and the public key from the same project. Restart the app after changing the file. |
| "Confirm your email address" | Complete the verification email or check whether the user was auto-confirmed when created in Supabase. |
| "Your work account has no app profile" | In **Authentication → Users**, find the confirmed work account. In **Table Editor → profiles**, check for a row with its Auth UUID. An account created before the schema may need an administrator to add the missing row using that UUID, email and full name. Assign the intended role and active status. |
| "This account has been deactivated" | Check the account status in **Table Editor → profiles** and the ban status in Supabase Auth. |
| "The app could not load your profile" or "could not load organisation settings" | Check the Supabase connection and apply any pending migrations in order. |
| An employee says "Not enough annual leave" | Their balance for that calendar year is used up. HR can raise the allowance in Policies & Holidays. |
| A manager sees no approvals | The employee has no line manager set on the People page. Requests from managers, PMs and leadership go to HR, not to their own line manager. |
| "You do not have an active line manager…" | Employees (and HR / admin users) need an active line manager to submit. Set one on the People page. |
| "There is no active HR approver…" | Managers, PMs and leadership are approved by HR. Give at least one active person the HR role. |
| "You are not assigned to this project" | Ask the project manager (or HR) to add you to the project team on the Projects page. |
| HR cannot approve an employee's request | Working as designed: employees' requests are decided by their line manager only. |
| "The 30-minute editing period has ended" | Working as designed. Ask the manager to use **Request changes** on that day; the employee can then correct and resubmit it. |
| "Time can only be logged for today, or a recent working day…" | Back-dating is off (today only) or the chosen day is outside the window / not a working day / already reviewed. An administrator sets the window in **Policies & Holidays → Working schedule**. |
| "…overlaps approved leave" when logging time | You are on approved leave for that session. Log work outside the leave session, or ask your approver to cancel the leave first. |
| An employee wants to cancel approved leave | They open **My Leave**, use **Request cancellation** on the (future) approved request; their approver approves it under **Approvals → Cancellations**. The balance is released only when approved. |
| A "work/leave conflict" appears | Someone logged work on a day they also have approved leave. An authorised approver resolves it under **Approvals → Conflicts**; no time entry or leave is deleted. |

## 6. Checking the database and running the tests

**Check that a migration is installed (safe, read-only):** in Supabase open **SQL Editor → New query**, paste all of `supabase/tests/verify_0005_supabase.sql` (or `supabase/tests/verify_0006_supabase.sql` for the schedule / sync / conflict update) and click **Run**. Every row should show `ok = true`; the *info* rows list things to act on (for example, people without an active line manager, or open work/leave conflicts).

> The other files in `supabase/tests/` (`00_…` to `50_…`) are **local test files**. They use `psql` commands and create fake users, so they must never be run in the Supabase SQL Editor. Each one stops itself if it detects a Supabase database.

**Permission tests (optional, for developers):**

`supabase/tests/` checks role permissions, working schedules, back-dating, leave and timesheet sync, cancellation, balances, availability and atomic policy saves. Run it against a **local PostgreSQL 15+** server with a role that can create test databases:

```bash
PGHOST=localhost PGPORT=5432 PGUSER=postgres ./supabase/tests/run_local_tests.sh
```

The runner creates a temporary database, reports each check and exits with an error if an assertion fails.

Run `npm run typecheck` and `npm run build` to check the Next.js app.
