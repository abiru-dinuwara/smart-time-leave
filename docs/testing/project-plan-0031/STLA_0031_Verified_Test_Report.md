# STLA 0031 — Automatic fixed-budget project planning
## Verified local results
| Test set | Passed | Failed |
|---|---:|---:|
| TypeScript unit and server-rendered UI regression tests | 410 | 0 |
| 0027 project planning database assertions | 64 | 0 |
| 0028 role permissions database assertions | 66 | 0 |
| 0029 prior bug reproduction assertions | 3 | 0 |
| 0029 repaired project creation database assertions | 24 | 0 |
| 0030 project reconciliation database assertions | 26 | 0 |
| 0031 automatic project planning database assertions | 42 | 0 |
| Total automated tests and database assertions | 635 | 0 |
| Browser responsive layout checks (Overview, Team, Planned Hours; 1440/390/320px) | 9 | 0 |

TypeScript typecheck and Next.js production-mode webpack build passed locally. Browser tests used Chromium rendering real React components with synthetic data and confirmed no page-level horizontal overflow, including the open optional weekly limit form. They are not authenticated live end-to-end interactions.

New local PostgreSQL assertions cover one employee's exact 40/40/20h distribution, 5 × 20h equal share of a fixed 100h budget, adding/removing employees, repeated refresh without duplicate allocation, optional limit/pause/reset, shorter and restored deadlines, full and part-time schedule distribution, holiday handling, cross-project commitment limits, archive/reactivation, historical/prior effort preservation, the legacy compatibility RPC, HR capacity and CEO report agreement, role permissions and direct raw table write denial. Migration 0031 was applied twice against the disposable database; historical migration assertions were run in sequence before 0031. Test fixture data uses the local Supabase stub; full historical SQL/concurrency suite was not rerun.

The source archive includes the 0031 migration, new SQL suite and logs, generated UI screenshots and layout metrics. The test report is based on local execution, not a live Supabase/PostgREST/Vercel test. No production environment was changed.

## Behaviour and limitations
Budget is shared, not multiplied. Automatic generation occurs on project team changes, explicit project budget/date changes, reactivation and optional rates. Refresh plans after later changes to leave, employee schedules, approved work or other-project commitments. Existing past allocations and actual timesheets are preserved. Existing latest future manual rates are carried forward as optional caps; old manual date windows are replaced by the project's dates during the upgrade. Future allocations are rebalanced within the project dates and a maximum two-year planning horizon; a shortfall is warned rather than silently extending the deadline. The project owner is included only when explicitly configured as a planning participant.
