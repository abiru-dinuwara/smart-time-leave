# Update 0015 — Phase 1: leave assistant, exports, reminders, Team Week, capacity

This update adds the Phase 1 features of the "Smart time & leave assistant" brief.
Everything builds on the existing rules: the database still decides who may see and
approve what, and nothing is ever approved or submitted automatically.

| Feature | Who | Where |
|---|---|---|
| **Plain-language leave** ("off next Friday afternoon") | Everyone with personal leave | My Leave → New leave request → *Describe your leave* |
| **Reports & Exports** (CSV for Excel / Sheets) | Managers, PMs, HR, CHRO, CEO and Admin (only their own scope) | Side menu → Reports & Exports, plus *Download CSV* on Approval History, Audit Logs and Capacity |
| **Reminders** (in-app, email, Slack) | Switched on by the System Administrator | System Settings → Reminders |
| **Team Week** (time + leave together, approve after review) | Manager, CHRO, CEO | Side menu → Team Week, or Approvals → *Team week* |
| **Capacity forecast** | Manager (team); HR (organisation, projects); CHRO, CEO (team, organisation, projects); PM (own projects) | Side menu → Capacity; Manager dashboard tile *Capacity next week* |

## 1. Plain-language leave

The leave assistant already existed in the code (`src/lib/leave-assist`) but no page used it.
It is now shown above the normal leave form.

* The person types a request such as *annual leave next Friday*, *sick tomorrow morning*
  or *2 days after the PAY deadline* and clicks **Check dates**.
* Exact dates → it shows them (working days, balance) and **Use these dates** copies them
  into the form. The person still adds a reason and clicks **Submit request**.
* Missing or ambiguous (e.g. *11/12*, *after the release* with two releases) → it asks, with
  one-tap answers. It never guesses.
* Impossible (past dates, not enough balance) → it says why and suggests an alternative.
* It saves nothing. Submitting goes through the same `saveLeave` action and database checks.
* It is rule-based (no external AI service), so it works offline and sends no data anywhere.

## 2. Reports & Exports

All files are CSV (UTF-8 with BOM, opens correctly in Excel). Text cells that start with
`=`, `+`, `-` or `@` are prefixed with an apostrophe so a spreadsheet never runs them as a
formula. Files are built on request and not stored.

| File | Who | Contents | Limits |
|---|---|---|---|
| Approval history | Manager, CEO (own scope); HR, CHRO (organisation) | Same filters as the page | 5,000 rows |
| Payroll summary | HR, CHRO | Per person: scheduled, approved, awaiting-approval hours; approved leave days by type; working days not submitted | ≤ 3 months; **audited** |
| Leave balances | HR, CHRO | Allowance, used, pending, remaining per person and type | **audited** |
| Project effort | PM (own projects); HR, CHRO, CEO (all) | Per project and person: approved, awaiting approval, not yet submitted hours, with the project plan | ≤ 13 months |
| Capacity | Same as the Capacity page | Per person per week | ≤ 12 weeks |
| Audit log | System Administrator | Same filters as Audit Logs | 20,000 rows |

Payroll, leave-balance and project-effort data come from new database functions
(`payroll_export`, `leave_balances_export`, `project_effort_export`) that check the role
themselves, so the rule holds even if the web page is bypassed.

## 3. Reminders

Off by default. The System Administrator turns them on in **System Settings → Reminders**.

* **Who is reminded, once a day on the configured scheduler:**
  * people who track time, have an approver, are scheduled to work today, are not fully on
    leave and have not submitted today's timesheet;
  * Managers, CHROs and CEOs with requests (leave, timesheets, cancellations) waiting longer
    than the chosen number of hours (default 24).
* **Channels:** always an in-app notification; plus email (Resend) and/or Slack if switched on
  and configured. Slack with a **bot token** sends a direct message to each person (matched by
  email). Slack with an **incoming webhook** posts one summary with counts to a channel —
  never names, so nobody is singled out in public.
* **Never twice:** `reminder_log` records each reminder; a person gets at most one reminder of
  each kind per day, however often the job runs. The System Settings card shows the last 14
  days as counts.
* **Send reminders now** runs today's reminders immediately (even if switched off) — useful to
  test the set-up. It still never reminds anyone twice.

### Set-up (server environment variables, see `.env.example`)

| Variable | Needed for |
|---|---|
| `SUPABASE_SERVICE_ROLE_KEY` (or `SUPABASE_SECRET_KEY`) | Any reminder run (same key as account creation) |
| `CRON_SECRET` | The daily job (`/api/cron/reminders`). Vercel Cron sends it automatically. |
| `APP_URL` | Full links in emails and Slack (optional) |
| `RESEND_API_KEY`, `REMINDER_FROM_EMAIL` | Email |
| `SLACK_BOT_TOKEN` *or* `SLACK_WEBHOOK_URL` | Slack |

**Schedule (corrected).** `vercel.json` runs `/api/cron/reminders` once a day, nominally
at **12:30 UTC (18:00 in Asia/Colombo)**. On the daily schedule, System Settings displays
the fixed nominal time in the organisation time zone and does not offer an unsupported
custom hour. The single scheduled run sends eligible reminders even if a previously saved
custom hour is later; actual execution time may vary on Vercel Hobby. The original preference
is retained in the database. No database migration is required.

On a hosting plan that supports hourly Vercel Cron, change the reminder job's expression to
`"30 * * * *"` (or `"0 * * * *"`) and redeploy. The application reads that same expression,
automatically restores the editable local hour, and sends on the first hourly invocation
at or after it. Duplicate recipients are still prevented by the existing database lock.
Keep the existing Jira job and cron authentication intact. Any other scheduler calling the
same URL must send `Authorization: Bearer <CRON_SECRET>`; the application's schedule mode
is determined by the expression in `vercel.json`. Do not set an hourly legacy cron on a plan
that supports daily runs only.

## 4. Team Week

For one week (Mon–Sun) and each person assigned to the approver: target hours (schedule minus
approved leave), logged hours, timesheet status, holidays, approved and pending leave, and open
conflicts — in one view. Below each person, the items waiting for a decision are listed with
their details (every entry; the leave reason).

The approver ticks what they have reviewed and clicks **Approve selected** (confirmed in a
dialog). Each item is approved through the normal database decision with the **version shown
on the page**, so:

* if the requester changed it meanwhile, that item is refused ("changed after you opened it");
* a timesheet day with an open work/leave conflict cannot be ticked;
* items that fail are listed by name; the others are still approved.

Nothing is pre-ticked. Rejecting or requesting changes stays on **Approvals**, where a
comment can be written for each request.

## 5. Capacity forecast

`public.capacity_forecast(from, to, scope, project)` returns, per person per ISO week:
scheduled minutes, approved-leave minutes, **pending**-leave minutes and available minutes,
using each person's effective working schedule and company holidays.

* **My team** (Manager, CHRO, CEO): people validly assigned to them.
* **Organisation** (HR, CHRO, CEO): everyone with a personal workflow.
* **Project team** (that project's PM; HR, CHRO, CEO): the active team plus the PM.

The page shows this week and next week as a percentage, a week-by-week table, a person × week
grid (low weeks in red, pending leave marked ⧗), and plain-language warnings for weeks below
70 % (or that would fall below 70 % if pending leave is approved). For a project with planned
hours and a deadline within 13 weeks, it compares the planned work still remaining with the
team's available hours before the deadline.

Pending leave is shown separately because it may still be rejected: it is a risk, not a loss.

## 6. Database (migration 0015)

`supabase/migrations/0015_phase1_exports_reminders_capacity.sql` — one transaction; stops,
changing nothing, if 0014 is missing or 0015 is already applied. It only **adds**:

* functions `capacity_forecast`, `payroll_export`, `leave_balances_export`,
  `project_effort_export`, `save_reminder_settings` (signed-in users, each checks the role);
* functions `reminders_due`, `record_reminder` (**service role only**; signed-in users cannot
  call them);
* `org_settings` columns `reminders_enabled` (default **off**), `reminder_hour` (17),
  `reminder_email`, `reminder_slack`, `approval_reminder_hours` (24);
* table `reminder_log` (read: active System Administrator; write: only `record_reminder`).

Rollback (recovery only): `supabase/rollback/0015_rollback.sql`.

## 7. Deployment

1. Back up the database.
2. Run `0015_phase1_exports_reminders_capacity.sql` in the Supabase SQL editor.
3. Deploy this app build. Add the reminder environment variables you need and redeploy.
4. As System Administrator: System Settings → Reminders → choose the hour and channels →
   **Save** → **Send reminders now** to test → switch on **Send reminders every working day**.

If the app is deployed before 0015 is applied, existing features keep working; the Capacity page,
the 0015 downloads and the Reminders card say that database update 0015 is needed, and the Manager
dashboard simply hides the capacity tile.

## 8. Tests

* Database: `supabase/tests/97_update_0015_tests.sql` (58 checks: scopes and refusals for every
  role, leave and pending-leave arithmetic, exports and audit entries, reminder eligibility,
  once-a-day locking, permissions). Included in `run_local_tests.sh` for both the upgrade path
  and a fresh install, plus a second-run stop and a rollback/re-apply round trip.
* Unit tests (`npx tsx --test …`): `src/lib/csv.test.ts`, `src/lib/capacity.test.ts`,
  `src/lib/reminders/run.test.ts` (switch, hour, channels, no duplicates, webhook without
  names, failures), plus the existing `src/lib/leave-assist/parse.test.ts`.
