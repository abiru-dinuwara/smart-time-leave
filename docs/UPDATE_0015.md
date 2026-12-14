# Update 0015 — Project managers edit project details

Project managers can now change a project's details after creating it.

## What changed

| Area | Change |
|---|---|
| App | The project page (*Projects → a project*) has an **Edit details** panel for the project manager who owns the project. It edits the name, description, start date, deadline, planned hours and hours spent before this app. The project code stays fixed. The same checks as *New project* apply (shared in `src/lib/project-form.ts`): name 1–120 characters, description up to 1,000, real dates, deadline not before the start date, hours 0 or more. Dates can be cleared. |
| Database (migration 0015) | `public.projects` UPDATE is now column-level for signed-in users: only `name, description, start_date, deadline, planned_hours, prior_hours, status` can be changed. Before 0015 the owning PM could also rewrite the project `code`, `id` and `created_at` directly through the API. `status` stays updatable so Archive / Reactivate keep working. |

## Who can edit (unchanged)

RLS policy `projects_update` (update 0009) is not changed: only a **Project Manager** can update a project, only one whose `pm_id` is their own, and `pm_id` must stay their own.

| Role | Edit project details |
|---|---|
| Project Manager (owner) | Yes |
| Project Manager (other projects) | No |
| HR, CHRO | No (they still assign and unassign team members) |
| CEO | No (read-only) |
| Manager, Team Leader, Employee | No |
| System Administrator | No |

Every edit is written to the audit log by the existing `projects_audit` trigger ("Project update").

## Notes

- Moving a project's start date or deadline does not change time already logged. New or changed time entries outside the new dates need an explanation (update 0013).
- Details of an archived project can still be corrected by its owner.
- Changing the project manager of a project is still not possible in the app.

## Deploy order

1. Back up the database.
2. In the Supabase SQL editor run `supabase/migrations/0015_project_details_editing.sql` (it stops, changing nothing, if 0014 is missing or 0015 is already applied).
3. Deploy this app build.

The app's Edit details form also works before step 2 (it only changes columns that were always updatable); step 2 closes the code / id / created_at gap.

Recovery: `supabase/rollback/0015_rollback.sql` restores the 0014 privileges exactly.

## Tests

- `supabase/tests/98_update_0015_tests.sql` — 33 checks (column privileges; owner edits and every validation rule; code, owner, id and creation date refused; archive and create still work; audit entry; other PM, HR, CHRO, CEO, Manager, Team Leader and Employee refused; a former PM refused). Run by `run_local_tests.sh` on the upgrade path, after a rollback round trip, and on a fresh install.
- `src/lib/project-form.test.ts` — unit tests for the shared form checks.
- `npm run typecheck`, unit tests (`npx tsx --test src/lib/*.test.ts src/lib/*/*.test.ts`), full database suite pass.
