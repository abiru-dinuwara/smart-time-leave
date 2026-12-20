# Update 0029 — Project creation permission repair

## Symptoms
An active Project Manager submits the New Project form and sees the database permission error referring to update 0012. The server action uses Supabase insert with select('id').single(), equivalent to INSERT ... RETURNING id. Migration 0028 replaced the row-level read policy with a STABLE function that looks up the project by ID. That function cannot see a project being inserted in the same statement, so the returning row fails RLS and the insert rolls back.

## Fix
Apply supabase/migrations/0029_project_creation_returning.sql after 0028. This restores a direct row ownership test, but requires the current active PM role as well as pm_id = auth.uid(). Other existing access relationships still use can_read_project(id). No other role is granted project creation; former PM ownership alone does not grant access. No data is changed or deleted. The migration is transactional and was tested twice.

The SQL alone fixes the existing deployed application's project creation. Deploying the updated source later changes the outdated error message referencing 0012. Do not reapply earlier migrations to a current database. Back up and verify on staging first.

## Local evidence
- Migration 0027 historical fixture: 64 passed.
- Migration 0028 role fixture: 66 passed.
- Before 0029: 3 assertions confirmed the actual RLS failure and complete rollback.
- After 0029: 24 assertions passed, including returned ID, saved owner and planned hours, owner edit, duplicate rejection, all seven non-PM roles denied creation, former PM denial and authorised HR/CHRO/CEO read paths.
- Application tests: 405 passed.
- See docs/testing/role-workspaces/112_update_0029_before.json and 112_update_0029_after.json.
- Local PostgreSQL with repository Supabase-compatible test stub; live Supabase not modified or tested.

## Manual verification
After applying the migration, sign in with an active Project Manager account. Open Projects / New project. Use a unique project code, enter a name and planned hours (0 is allowed). Submit. The project should save and open its Team tab. Assignments and previously stored projects remain unchanged.

- Next.js production build and TypeScript typecheck passed after 0029.
