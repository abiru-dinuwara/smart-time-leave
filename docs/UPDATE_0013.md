# Update 0013 — QA Test 2 fixes

Fixes for the defects still open after QA Test 2 (bug log in `STLA_QA_Testing_with_Test2_BugLog_Filled.xlsx`).

## What changed

| Bug | Test | Fix |
|---|---|---|
| BUG-003 | STLA-061 | **Team-clash warning for the approver.** Each pending leave request in *Approvals → Leave requests* now shows a warning listing other team members (same assigned approver) who have pending or approved leave on overlapping dates. It is a warning only: Approve / Reject / Request changes still work. App-only change. |
| BUG-005 | STLA-097 | **Work outside planned project dates.** Logging time before a project's start date or after its deadline now shows a warning and asks for a short explanation (10–300 characters). With an explanation the entry is saved, the project manager gets a notification to review it, and the explanation is shown on the employee's timesheet and to the approver. Enforced in the database (migration 0013) as well as in the app. Entries inside the planned dates, and projects without dates, are unchanged. |
| BUG-004 | STLA-084 / STLA-082 | **Allowance reductions.** The HR/CHRO allowance save now goes through `save_leave_policies(jsonb, boolean)`: lowering an allowance below what people already have approved + pending is refused unless "I understand… I authorise this as an exception" is ticked, and the authorised exception is written to the audit log. On the database, HR and CHRO saves succeed (local test suite). If the live app still shows "You are not allowed to do that", the message now names the exact table/function that was refused (e.g. *permission denied for table leave_policies*) — record that text in the bug log. |

## Deploy order

1. Back up the database.
2. In the Supabase SQL editor run `supabase/migrations/0013_project_dates_allowance_exceptions.sql` (it stops, changing nothing, if 0012 is missing or 0013 is already applied).
3. Deploy this app build.

This build still works if step 2 has not been done yet: ordinary time entries and allowance saves fall back to the 0012 behaviour, and only a project-date explanation reports that a database update is needed.

Recovery: `supabase/rollback/0013_rollback.sql` (keeps the explanation column and its data).

## Not code changes

- **STLA-104 / STLA-108 (create accounts in the app):** set `SUPABASE_SERVICE_ROLE_KEY` (server-only, never `NEXT_PUBLIC_`) in Vercel → Project → Settings → Environment Variables, then redeploy. See `docs/UPDATE_0012_ACCOUNT_CREATION.md`.
- **STLA-026 (profile):** the 0012 build already links *My Profile* for every role (read-only). Editing profile fields is a product decision that has not been made yet.
- **STLA-112 (active account without approver):** intentional policy POL-02; change only with the product owner's approval.

## Tests

- `supabase/tests/96_update_0013_tests.sql` — 22 checks, run on both the upgrade path and a fresh install by `run_local_tests.sh`. Full suite: all database suites pass.
- `npm run typecheck`, `next build`, unit tests (`npx tsx --test src/lib/*.test.ts`) pass.

## Retest

STLA-061, STLA-097, STLA-084, STLA-082 after deploying. STLA-104 / STLA-108 after the environment variable is set.
