# Update 0028 — Task-first workspaces and database permissions

> Also apply update 0029 after 0028 to restore Project Manager project creation with INSERT RETURNING. See UPDATE-0029-PROJECT-CREATION.md.

## Install

1. Back up the database and save the previous deployment. Use a staging Supabase project first.
2. Apply migrations in order up to 0027. If your database already has 0027, do not replay earlier migrations.
3. Run **supabase/migrations/0028_role_workspace_permissions.sql** once, as the normal SQL migration administrator. It runs in a transaction and checks that 0027 is applied.
4. Deploy this matching source. No new environment variables or dependencies are required.
5. Run the read-only supabase/tests/verify_0028_supabase.sql schema check. Do **not** run 111_update_0028_tests.sql or other local fixture scripts on Supabase.
6. Test all roles with their real accounts in staging. No production database or deployment was modified in this work.

## Business roles

| Role | Main workspace | Permission boundaries |
|---|---|---|
| Employee | Personal dashboard, timesheet suggestions, leave and balances | Own records; own approver and relevant project choices. Accepting a suggestion creates a draft only. |
| Team Leader | Personal time and leave | No inferred team assignments, no approval/capacity authority. The current schema has no explicit leader-to-employee relation. |
| Project Manager | Projects, assigned people, milestones, Jira mapping, dated employee plans, effort reports | Own projects only. Capacity is not a PM workspace. Named team plans and approved/pending/draft hours remain in the project itself. |
| Manager | Requests, weekly review, approval history, availability, team capacity, scoped exports | Only validly assigned Employees, Team Leaders and PMs. Own personal workflow remains separate. |
| HR | People directory, policies, work schedules, holidays, payroll and approval history | Read-only approval history; no request decisions. Existing project team/allocations, capacity and utilisation features retained as secondary planning/insights. |
| CHRO | HR oversight, policies, payroll, reporting and direct approvals | Organisation HR permissions; approve requests only for assigned Managers and HR. Own workflow separate. |
| CEO | Aggregate utilisation, project summaries and executive reports | No named workforce capacity, employee overview or detailed project reports. Direct CHRO request details/review remain authorised. |
| System Administrator | Accounts, roles, reporting hierarchy, settings, immutable audit log and export | No business approval authority, no business reporting. Audit CSV remains within Audit Logs. |

## Business calculations and privacy

- **Period variance** = approved minutes minus planned minutes for the same dates. Awaiting approval and draft hours are displayed separately. A signed variance is not completion percentage or a performance judgment.
- **Lifetime budget used** = prior hours plus approved in-app hours; pending/draft time does not count. A project budget is not the sum of its dated individual plans.
- **Available today** requires a scheduled working day with available minutes after approved leave. Holidays, non-working days, full-day leave and unavailable data are not counted as available. Partial leave is separate.
- Raw profile visibility for Managers/CEO is restricted to their actual reporting relationship plus self and own approver; PMs have relevant own-project members and historical project workers. PM candidate search remains a deliberately limited, authorised RPC. A former PM cannot retain roster or effort-report permissions through an old ownership column.
- CEO aggregate catalogue does not return owner IDs/descriptions. Executive effort shows project-level plans, approved, pending and draft minutes and budget context only. A project with a single contributor may allow indirect inference from aggregate totals; this is not anonymisation or a small-group disclosure threshold.
- HR/CHRO project/people access is deliberately retained because it is part of the existing feature requirements. Administrator sees raw account administration records and audited events, not business reports.
- The existing approval hierarchy is unchanged: Employee/Team Leader/PM → assigned Manager; Manager/HR → assigned CHRO; CHRO → assigned CEO. No self approval.

## Test evidence

See docs/testing/role-workspaces/ for assertion-level local database results, app test output and responsive fixture checks. The testing database uses synthetic people and a Supabase-compatible local PostgreSQL stub; no real provider or production user account was accessed. UI screenshots are local synthetic component fixtures, not real account screenshots or end-to-end deployment evidence.

Local run commands: npm test; npm run typecheck; NEXT_TELEMETRY_DISABLED=1 npm run build -- --webpack; and bash supabase/tests/run_local_tests.sh with an authorised throwaway PostgreSQL server. The latter runs earlier migrations at their historical stages, then 0028 and the new tests. Tests in this update were run with the embedded local PostgreSQL runner, not a real Supabase server.
