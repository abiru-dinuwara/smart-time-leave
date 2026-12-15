# Role parity fixes

Goal: everyone with the same role gets the same menus, buttons and approval features.

## Why one Manager showed approval features and another did not

The menus and pages are chosen by role only (`src/lib/nav.ts`, the `require…` guards in
`src/lib/auth.ts`), so every Manager already had the same Approvals menu and page. What differed
was data:

1. **Who is assigned to them.** A request reaches only the approver set in
   People Management → Reporting Hierarchy (`profiles.manager_id`). A Manager with nobody
   assigned has an empty queue, so no Approve / Reject / Request changes controls appear.
2. **Time tracking.** "My Timesheet" and "Log time" only appear when time tracking is on for that
   person (People Management → edit the person → "Tracks time?").

The dashboard also hid its approvals button when nothing was waiting, which made the two
Managers look different.

## What changed

| File | Change |
|---|---|
| `src/app/(app)/page.tsx` | Every approver (Manager, CHRO, CEO) always has an **Approvals** button in the dashboard header, even when nothing is waiting. A notice explains when nobody is assigned to them yet. |
| `src/app/(app)/_dashboard/ManagerSection.tsx` | Added the **Cancellations & conflicts** tile (the CEO already had it; the header count included these but no tile showed them). The team list counts only valid assignments. |
| `src/app/(app)/_dashboard/OrgSections.tsx` | CHRO gets the **Cancellations & conflicts** tile and, like HR, the **Approval routing issues** tile. Tiles link to the right Approvals tab. |
| `src/app/(app)/approvals/page.tsx`, `src/app/(app)/team/page.tsx`, `src/lib/auth.ts` | "Assigned to you" lists and counts include only people whose role actually routes to this approver (same rule as `public._assigned_approver`). |
| `src/app/(app)/approvals/history/page.tsx` | The Role filter lists only the six roles that send requests. |
| `src/app/(app)/people/roles/page.tsx` | The permission matrix now lists every feature in the menus (approvals queue, approval history, team availability, employee overview, projects, people directory). |
| `src/lib/types.ts` | New helper `rolesApprovedBy(role)`: the inverse of `routeForRole`. |

No database change. The database role suite (`supabase/tests/run_local_tests.sh`) still passes.

## To check after deploying

Sign in as each Manager: both show the same menu and the same Approvals button. A Manager with
nobody assigned sees the notice; assign people in Reporting Hierarchy and their requests appear.
