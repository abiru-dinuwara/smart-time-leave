# UPDATE 0011 — Actual Test Results

Recorded from real runs in the release build environment. Nothing here is estimated.
Tests that were **not** run are listed as such.

## Environment

- Linux container, PostgreSQL 16 (local cluster, Unix socket `/var/run/postgresql`),
  Node.js with the project's `package-lock.json` dependencies.
- The database runner creates and drops its own throwaway databases
  (`stl_test_<pid>_<random>`, `_fresh`, `_fresh10`, `_fresh11`) and refuses non-local hosts.
  It uses a local Supabase stub (`00_supabase_stub.sql`: `auth.users`, `auth.uid()`,
  roles `anon`/`authenticated`/`service_role`); it is **not** Supabase itself.
- No Docker daemon, no Supabase project and no network access to one were available,
  so nothing was run against Supabase, and no browser test was run.

## 1. Full database runner (all suites, 0001 → 0011, upgrade + fresh install)

Command:

```bash
PGHOST=/var/run/postgresql bash supabase/tests/run_local_tests.sh
```

(run as the `postgres` OS user). Exit code **0**; final line `ALL DATABASE SUITES PASSED`;
wall time 23.6 s.

| Group | File | Executed | Passed | Failed | Skipped |
|---|---|---|---|---|---|
| Role / permission (0001–0005) | 40_role_tests.sql | 132 | 132 | 0 | 0 |
| UPDATE 0006 | 50_update_0006_tests.sql | 81 | 81 | 0 | 0 |
| UPDATE 0007 policies | 60_leave_policy_tests.sql | suite (raises on any failure) | passed | 0 | 0 |
| UPDATE 0008/0009 staged refusal | runner check | 1 | 1 | 0 | 0 |
| UPDATE 0008/0009 hierarchy | 70_approval_hierarchy_tests.sql | 275 | 275 | 0 | 0 |
| UPDATE 0010 | 80_update_0010_admin_leave_tests.sql | 217 | 217 | 0 | 0 |
| UPDATE 0010 concurrency | 82_concurrency_0010.sh | 3 | 3 | 0 | 0 |
| UPDATE 0011 applied to populated 0010 DB | migration run | 1 | 1 | 0 | 0 |
| UPDATE 0011 second run refused ("UPDATE 0011 STOPPED") | runner check | 1 | 1 | 0 | 0 |
| **UPDATE 0011 QA** | **90_update_0011_qa_tests.sql** | **152** | **152** | **0** | **0** |
| **UPDATE 0011 concurrency (C1–C5)** | **91_concurrency_0011.sh** | **5** | **5** | **0** | **0** |
| Fresh install through 0009 | 71_fresh_install_tests.sql | 20 | 20 | 0 | 0 |
| Fresh install through 0010 | 81_fresh_install_0010_tests.sql | 18 | 18 | 0 | 0 |
| **Fresh install through 0011** | **92_fresh_install_0011_tests.sql** | **21** | **21** | **0** | **0** |

Upgrade notices printed by 0011 on the populated test database (expected review items, not
failures): `leave_days_drift — 2`, `no_approver — 12`, `pending_without_approver — 4`;
`Approved leave snapshots: 27, flagged uncertain: 0`.

Coverage of the 0011 suites, by group: leave day calculation with custom schedules and
holidays, snapshots and release, cross-year preview, text limits and no truncation,
zero-minute half days, clash by person id, revision-checked leave and timesheet approval,
stale-content refusal, overlap refusal, conflict-resolution verification, non-tracking
users, back-dating and deadlines, approval re-validation, settings/policy validation and
impact functions, schedule rules (exempt roles, applied overrides), project validation and
`project_hours` scope, dashboard functions (`team_availability`, `org_overview`,
`team_leave_clash`, `my_approver`), privacy of per-person helpers, email uniqueness,
preflight function access, and that the old decision signatures no longer exist.

## 2. TypeScript

```bash
npx tsc --noEmit
```

Result: **passed** (no errors).

## 3. Production build

```bash
npm run build
```

Result: **passed** (Next.js production build compiled; all routes generated). The project
has **no lint script** (`npm run lint` does not exist), so no lint was run.

## 4. Validation helper check (ad hoc)

`src/lib/validation.ts` helpers (`tooLong`, intent checking, text counting) compiled with
`tsc` to a scratch directory and exercised with `node`: **12 executed, 12 passed, 0 failed**.
This script is not part of the repository (the project has no unit-test framework).

## 5. Not executed

| Test | Reason |
|---|---|
| Browser / Playwright smoke test of the UI | No Supabase backend available (no Docker, no project credentials). The UI changes are verified only by type-checking, build, and the database tests behind them. |
| Mobile layout checks (UX-14) | Same reason. |
| `verify_0011_supabase.sql` on a real Supabase project | No project available; the script was run on the local test databases before and after 0011 and parsed/returned rows in both states. |
| Applying 0011 to staging/production | Not authorised and not available. |
| Load / performance testing | Out of scope. |

Use `docs/UPDATE-0011.md §16` for the manual verification that must be done on staging.
