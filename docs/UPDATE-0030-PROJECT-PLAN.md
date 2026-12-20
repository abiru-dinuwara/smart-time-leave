# Update 0030 — consistent project allocations and effort budgets

## What changed

Project overview and the PM dashboard previously showed only the current ISO week. A saved allocation in a later week could therefore appear to have been lost. Capacity had a separate default horizon, and a project ID without a scope could open organisation-wide capacity instead. The save action already invalidated the layout; this was primarily a date-range and reporting problem.

- Project Overview, PM dashboard and PM project cards now show all-date allocated hours separately from weekly planned and approved hours.
- Plan shows weekly allocation rate, effective total for each period, average scheduled workday, fixed budget, unallocated budget and remaining actual budget. Choose a week directly, or follow a saved plan's View week link.
- HR/CHRO project capacity opens the project and requested date range, displays the same all-date totals, and separately shows the selected project's commitments in the displayed active-team range. Workload matrix still shows all-project commitments, not just the selected project, so overload is not hidden. CSV uses the same selected period and scope, and continues to report all-project workload per person and period.
- The fixed budget is not recalculated or overwritten when allocations change. Explicit project settings changes remain possible for an authorised project owner.
- Zero budget means not set (existing convention), not a zero-hour limit. Overspending and overplanning are shown, not silently clamped. Approved leave reduces availability but does not silently delete a saved allocation. Pending leave remains a risk, not deducted capacity.
- Allocation rates are distributed across each person's effective scheduled workdays, with exact minute rounding and zero allocation on holidays/non-working days. Partial weeks count only the covered scheduled workdays. The average displayed is scheduled hours / actual scheduled working days in the saved period (not a hardcoded 8h). Historical totals follow the same effective-date calculation as the existing effort report; holiday/schedule corrections can change derived plan totals.
- PM sees own projects and schedule averages only; no capacity workspace or leave-availability total. HR/CHRO see authorised project details and capacity; Manager retains team capacity; employee, team leader, CEO and admin cannot call the new raw plan totals RPC. Existing roles and provider integrations are unchanged.

## Example

Budget 100h, prior effort 10h, two weeks planned 20h/week for a 40h/week full-time employee and 9h/week for an 18h/week part-time employee: allocated 58h; unallocated 32h. If 12h is approved within the app, remaining actual budget = 78h. Approved and allocated time are NOT added to each other. If the planning week is in the future, the current week can correctly show 0h while the all-date total is 58h.

## Install (system owner only)

1. Back up the database and verify the existing migrations through 0029 are applied.
2. Apply `supabase/migrations/0030_project_plan_reconciliation.sql` once in the target project's Supabase SQL Editor (safe reapplication tested locally).
3. Deploy the matching code only when authorised. This delivery has not deployed or modified production.
4. Open Projects > a project > Plan; assign an eligible employee, save a future allocation, confirm total and fixed budget, then use View week. HR/CHRO: open Capacity > Project team > Workload plan and select the same date.

If update 0030 is missing, the UI reports the all-date totals as unavailable instead of inventing zeros.

## Verification

See `docs/testing/project-plan-0030/` for logs and SQL assertion details, and `supabase/tests/113_update_0030_tests.sql` for the new automated database tests. Run `node --import tsx --test "src/**/*.test.ts"` and `npm run typecheck`. The local SQL runner `supabase/tests/run_local_tests.sh` includes 0030 after 0029. Do not run test fixtures on production.
