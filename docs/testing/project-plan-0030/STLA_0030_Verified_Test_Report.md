# STLA 0030 – Project allocation and budget reconciliation
## Local verified test results
| Test suite | Passed | Failed |
|---|---:|---:|
| TypeScript unit and server-rendered UI regression tests | 407 | 0 |
| 0027 project planning DB assertions | 64 | 0 |
| 0028 role permission DB assertions | 66 | 0 |
| 0029 pre-migration reproduction assertions | 3 | 0 |
| 0029 repaired project create assertions | 24 | 0 |
| 0030 new allocation reconciliation DB assertions | 26 | 0 |
| Total automated assertions/tests across these runs | 590 | 0 |

TypeScript typecheck: passed. Next.js production build (local webpack): passed. 
Database tests ran in disposable embedded PostgreSQL with the Supabase local stub, applying 0030 twice. No production data or deployment was touched. The new SQL suite verifies future-plan totals, independent current-week totals, full-time and part-time average schedule, matching project effort and HR capacity data, fixed budget, edit without duplicates, holiday handling, ended plans and all eight role permissions. Rendered component tests verify project overview, plan, capacity date and scope selection, PM dashboard and budget reconciliation, alongside existing regression tests.

The complete source archive includes SQL and test logs under docs/testing/project-plan-0030. This is not a live Supabase/PostgREST or Vercel browser test. Tests render actual React server components with synthetic query responses; they do not replace manual end-to-end interaction after applying the migration. The listed previous-migration assertions were run before 0030 in sequence; new assertions were run after 0030. The entire historical SQL/concurrency suite was not rerun.

## Formula and decisions
Fixed effort budget = project creation estimate (unless explicitly edited by the authorised owner).
Total allocated = all effective allocation minutes over saved plan periods.
Unallocated budget = fixed budget − prior actual hours − allocated hours.
Remaining actual budget = fixed budget − prior actual hours − approved in-app hours.
Do not combine allocated and approved hours (they may refer to same work).
Capacity = scheduled hours − approved leave, compared with all project commitments. The selected project's commitment total covers the active team in the selected range, so may differ from the all-date total. Pending leave is flagged. No hardcoded 8-hour calculation.
