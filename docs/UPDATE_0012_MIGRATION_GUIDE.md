# UPDATE 0012 — Migration Guide

Migration file: `supabase/migrations/0012_qa_remediation_security_stability.sql`
Preflight / post-check (read-only): `supabase/tests/verify_0012_supabase.sql`
Recovery script: `supabase/rollback/0012_rollback.sql`

> Nothing in this update has been applied to any live database. Apply it yourself, staging first.

## 1. Prerequisites

* Migrations **0001 … 0011 applied**. 0012 stops with *"UPDATE 0012 STOPPED — nothing was changed. Apply
  0011_qa_validation_integrity.sql first."* if 0011 is missing.
* **About 0011:** the original 0011 file failed on databases where the old `decide_leave(uuid,text,text,jsonb)`
  overload was missing (error 42883). The corrected file, which drops every old overload in a loop, is now the copy
  in this repository. **If your database already has 0011, do not run it again** (it stops on a second run anyway).
  The corrected file is for installations that have not applied 0011 yet.
* A **backup** of the database (Supabase → Database → Backups, or `pg_dump`).
* A **staging** copy of production to rehearse on.
* The 0012 application build ready to deploy right after the migration.

## 2. Preflight (read-only)

Supabase → SQL Editor → New query → paste **all** of `supabase/tests/verify_0012_supabase.sql` → Run.

* Every **prerequisite** row must be `true`. If "0011 impact helpers present" is `false`, 0011 is not fully
  applied. That alone makes *Save policies* fail (BUG-003): fix it first.
* **projects** rows: "Five-day project visibility installed = true" means your database has the policy that blocks
  Project Managers from creating projects (BUG-001). "PM project creation can return the new row = false" confirms it.
* **schema 0012** rows are expected to be `false` before the migration.

## 3. Apply

1. Supabase → SQL Editor → New query → paste **all** of `0012_qa_remediation_security_stability.sql` → **Run** (one run).
   It runs in a single transaction: either everything applies or nothing changes.
2. Expected notices (wording varies with your installation):
   * `UPDATE 0012: projects_read corrected …`, or `… left unchanged (is_member())` if you never applied the five-day file;
   * `UPDATE 0012: can_read_project() not present … nothing to correct.` (installations without the five-day file);
   * `… is no longer callable by app users …` (five-day installations only);
   * `UPDATE 0012 applied. …`
3. Running it a second time stops with *"0012 has already been applied"* and changes nothing.

## 4. Deploy the application

Deploy the 0012 build **immediately after** the migration:

* The 0012 build calls `add_holiday`, `remove_holiday` and the new `set_employee_schedule(…, p_ack_historical)`.
  If the build runs against a database without 0012, those actions show *"This action needs a database update that
  has not been applied yet"* and save nothing.
* The 0011 build against a 0012 database: schedule overrides and past-dated holiday changes fail, because the old
  8-argument function is gone and past-dated holiday writes are guarded. Everything else keeps working.
  Keep the gap between migration and deployment short.

Environment variables: see `docs/UPDATE_0012_ENVIRONMENT_CONFIGURATION.md`. No new variable is required.

## 5. Post-migration verification

1. Run `verify_0012_supabase.sql` again. Every **prerequisite** and **schema 0012** row must be `true`.
2. In the app (staging):
   * As a **Project Manager**: Projects → create a project → it opens on its detail page (STLA-095).
   * As **HR** and as **CHRO**: Policies & Holidays → change the Annual allowance → *Leave policies saved*. Tick
     "No annual limit": the number box is disabled (STLA-082 / 084).
   * As **HR**: set a schedule override with a past effective date → refused without the box and a reason. With
     both, it is saved. The System Administrator sees the before / after / reason entry under Audit Logs (STLA-093 / 088).
   * Add a holiday on a past date → needs the box and a reason. Remove a past holiday → needs a reason.
   * As an **Employee**: My Profile is in the menu (STLA-026). My Timesheet → Week → "Next week" past next week and
     "Go to week" show future approved leave, with no Open button on future days (STLA-073).
   * As **CHRO** / **CEO**: Projects lists projects (five-day installations).

## 6. Rollback / recovery

Preferred: **restore the backup** taken in step 1 and redeploy the 0011 build.

If a restore is not possible: run `supabase/rollback/0012_rollback.sql` (one transaction) and redeploy the 0011
build at the same time. It restores the 0011 / 0010 / 0006 definitions changed by 0012 and removes the 0012
functions and trigger. It **keeps all data** written while 0012 was live (schedules, holidays, audit entries).
Warning: on five-day installations, the rollback brings BUG-001 back.

Local verification of the rollback (executed): applying 0012 then the rollback produced a schema identical to
before 0012 on both the upgrade and the fresh-install databases. The only differences in `pg_dump` were its random
session tokens and the owner of the recreated function (the local role). The runner also checks that rollback
followed by re-applying 0012 leaves the schema identical, and that a second rollback stops changing nothing.

## 7. Running the local test suite (developers)

Only against a **throwaway local PostgreSQL 15+**. Never against Supabase (the scripts refuse to run there).

```bash
PGHOST=/var/run/postgresql PGUSER=postgres bash supabase/tests/run_local_tests.sh
```

It ends with `ALL DATABASE SUITES PASSED`.
