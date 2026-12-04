# UPDATE 0011 test results

The baseline was the supplied 0010 archive. The final runs used Node 24.22.3, npm 11.19.1, Next.js 16.5.0, and PostgreSQL 16.16. The PostgreSQL container was created for this task with networking disabled, no host mounts, and an isolated volume. The runner created disposable synthetic databases through the container's local socket. No live credentials were used.

## Executed commands and results

| Command or suite | Executed | Passed | Failed | Blocked |
|---|---:|---:|---:|---:|
| npm ci using the supplied lockfile | 1 | 1 | 0 | 0 |
| npm run typecheck | 1 | 1 | 0 | 0 |
| npm run build | 1 | 1 | 0 | 0 |
| Historical role, schedule, policy, hierarchy, administrator and fresh-install database suites | 743 | 743 | 0 | 0 |
| Historical two-session regressions | 2 | 2 | 0 | 0 |
| 0011 upgrade SQL suite | 60 | 60 | 0 | 0 |
| 0011 fresh path SQL suite | 60 | 60 | 0 | 0 |
| 0011 two-session regressions | 3 | 3 | 0 | 0 |
| Read-only preflight and post-migration verifier | 2 | 2 | 0 | 0 |
| HTTP sign-in and protected route smoke checks | 4 | 4 | 0 | 0 |
| Headless Chromium sign-in layout at 390 px and 1280 px | 2 | 2 | 0 | 0 |
| Signed-in browser journeys for eight roles | 0 | 0 | 0 | 8 |

The database command was PGHOST=/var/run/postgresql PGUSER=postgres bash supabase/tests/run_local_tests.sh, run inside the disposable container. The historical suites ran at 0005, 0006, 0007, 0009 and 0010 as appropriate. Migration 0011 was then applied to the populated database and the clean-install fixture database. The results before 0011 reproduced the passing 0010 baseline. The 0011 verifier flagged synthetic accounts with incomplete approver assignments, as intended.

The HTTP smoke test observed 200 on /login and 303 to /login from /leave, /timesheet and /approvals. The final browser smoke used Playwright with the system Chromium and confirmed visible email, password and submit controls, with no page-width overflow at either width. An earlier headless CLI attempt hung and was superseded by the passing Playwright checks. Browser dependencies used for the smoke test are outside the shipped project.

## Required QA groups

The SQL counts below are a partition of the new 60 assertions run on each of the two database paths. A zero blocked value means the listed scripted checks ran. The remaining column identifies requirements without a matching executed check.

| Group | Executed across both paths | Passed | Failed | Blocked scripted cases | Remaining scope |
|---|---:|---:|---:|---:|---|
| A. Leave | 44 | 44 | 0 | 0 | End-to-end preview, representative browser dates and form failures, and further historical reconciliation fixtures |
| B. Timesheets | 18 | 18 | 0 | 0 | Backdated redirects and dates, weekly navigation and correction UI in a signed-in browser |
| C. Form and settings validation | 8 | 8 | 0 | 0 | Server Action validation across all forms and error injection |
| D. Administrator and accounts | 14 | 14 | 0 | 0 | Supabase Auth identity creation, concurrent duplicate emails and browser recovery |
| E. Approval and concurrency | 31 | 31 | 0 | 0 | Includes three new two-session tests. Additional lock combinations and all role pairs through the new app need staging coverage |
| F. Dashboard and project data | 8 | 8 | 0 | 0 | Authenticated project reporting and complete dashboard workflow checks |
| G. Migration compatibility | 2 | 2 | 0 | 0 | Populated and fresh fixture application. Real legacy anomalies need operator review |

Earlier QA fixture iterations failed when the test attempted to specify a leave request ID through a column the existing API intentionally protects. The fixture was changed to use the same database-generated ID as the app, and the full suite was rerun. Migration files 0001–0010 and the package lock were compared against the source archive without differences. No unexecuted cases are counted as passing.
