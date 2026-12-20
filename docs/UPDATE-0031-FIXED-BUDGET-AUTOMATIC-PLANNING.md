# Update 0031 — Fixed project effort and automatic planning

## Install
Apply `supabase/migrations/0031_fixed_budget_auto_planning.sql` after all updates through 0030. Back up the target database before applying it. Deploy the matching code only after the database update. This is a local-tested delivery, not a production deployment.

## What the user sees
- Overview shows the fixed lifetime project estimate, and **Weekly effort by person → Planned** is read from the same daily allocation engine as project reports and capacity. If the current week has no plan, Overview opens the first upcoming week with planned hours. The date picker and This week button let you explicitly change the viewed week.
- Assign employees normally on Team. No planning form is required. Team does not repeat planned/logged hours.
- Planned hours shows the fixed budget and remaining actual budget, optional weekly limits (40h default), a refresh button, and the generated dated weekly plan. Removed total allocated and budget not yet allocated cards/column.
- Project details no longer displays Allocated (all dates) or Budget not yet allocated. Other project functionality and the existing role boundaries remain.

## Business rules
1. Fixed project effort is a single lifetime estimate. Employee count, optional rates and plan generation never change it. The authorised owner can explicitly edit the estimate in Settings.
2. Future plan target = budget less prior effort, less the greater of past planned effort and approved in-app effort. Earlier planned and approved minutes may describe the same work, so they are not added twice. Earlier generated/manual plans and actual timesheets are retained. If earlier work already exceeds the budget it cannot be undone by the planner.
3. Assigning, unassigning, changing project dates/budget, reactivating and saving optional weekly limits regenerate future work in the same database transaction. The system reads each eligible employee's effective schedule, skips holidays and approved leave, and subtracts other-project bookings. Week by week, it shares available capacity proportionally, with integer-minute cumulative rounding. A full-time employee starting on a Monday with no conflicting commitments receives 40h, 40h, 20h for a 100h budget; five equal 40h schedules get 20h each in the first week.
4. Weekly hours in the optional adjustment form are a maximum, not an additive allocation. Default is 40 for that form; unmodified employees use their real schedules (the planner's maximum supported weekly rate is 80h). Optional dates restrict that person's planning window. Zero pauses planning. Reset removes the preference. PM owner time is excluded from automatic distribution unless the owner explicitly selects themselves for planning.
5. The deadline is never extended silently; a shortfall is shown as a warning. Planning spans at most 731 days from the later of today or project start. A missing or very distant deadline can still yield a shortfall beyond that horizon. No auto-submission or actual timesheet edits.
6. Stored generated daily minutes stay fixed until rebalance, so later leave or schedule changes do not silently rewrite plans; use **Refresh plan** after such changes, other project changes, or approvals. Capacity still exposes overload if a previously generated plan exceeds changed availability. Allocation priority between simultaneous projects is the order in which planning commits; other projects are not silently rewritten by a refresh.
7. On migration active projects are regenerated prospectively. The latest existing future manual rate per employee is retained as an optional cap and note; future legacy date windows are not retained (schedule is recalculated from project dates). Earlier records are retained, and replaced future manual rows are ended, not presented as active. Generated future rows are replaced on each rebalance. Migration is safely reapplied in the local fixture.
8. The scheduler is a private DB function called by guarded RPCs/triggers. PM may only manage owned projects; HR/CHRO retain their management authority. Other roles cannot change raw plans or preferences. Project and planner locks serialize scheduling. Existing reporting and capacity use the shared daily helper. Approved leave/cross-project details are not exposed to PM through new preference data.

## Manual verification after deployment
Create a new 100h project beginning on a future Monday with a deadline at least three weeks later. Assign a full-time employee with a 40h workweek, no approved leave or other commitments. Overview should select the appropriate plan week and show 40h, 40h, 20h on successive weeks. Assign another employee and check that the budget stays 100h and future hours are redistributed. For five employees with equal 40h schedules, first week should show 20h each. Shorten the deadline to a single weekday and verify the warning. Restore the deadline. In HR capacity select the same week and project, and compare the planned amount. Use only test data.

## Test evidence
See docs/testing/project-plan-0031 and supabase/tests/114_update_0031_tests.sql.
