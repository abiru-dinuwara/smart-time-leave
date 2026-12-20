# Project Manager workspace — usability update

> Update 0028 supersedes the PM Capacity page and its export links. PM retains project team plans and effort reports; capacity belongs to Manager/HR/CHRO. See UPDATE-0028-ROLE-WORKSPACES.md.

Baseline: `Smart_Time_Leave_Project_Manager_Logic_Fixed.zip` (update 0027). This update redesigns the entire Project Manager workspace, not just the Dashboard. Shared navigation, page hierarchy, styling and personal workflow screens also benefit other roles. It does not redesign every role's specialised workflow or change approval authority.

## Where to find each feature

| Screen | What you can now see and do |
|---|---|
| Dashboard | Active owned projects, unique eligible assignees, weekly planned hours, lifetime confirmed effort, weekly approved/pending/draft totals. Each project shows its code, deadline, budget left, team names and their planned hours. Expand All people & weekly effort for every person, including owner, unavailable and historical rows and people with zero recorded hours. My own time & leave and recent team changes can be expanded separately. |
| Projects | Active/Archived/All tabs, search by project name or code, direct New project action, easy-to-scan cards. Open the project, go to Team or Planned hours, or check Capacity. Archive and Reactivate are in the project's Settings. |
| Project → Overview | Assigned eligible people, confirmed lifetime effort, lifetime pending hours, weekly planned hours, deadline, weekly approved/pending/draft/total, all per-person effort, and description, start/end dates and budget details. |
| Project → Team | Named current assignments with department, assignment date/actor, weekly planned and total recorded hours. Search eligible employees by name/email, department and role; assign or unassign with existing confirmation. |
| Project → Planned hours | Add a plan by selecting an eligible person, From/To, weekly hours and an optional note. The existing plans show employee, dates, hours and Current/Upcoming/Past/Ended status; edit or end allowed plans only. Check Capacity links to the same project. |
| Project → Milestones | View dated milestone names, type and date. Expand Edit milestone, or create/remove using existing permissions. |
| Project → Jira mapping | View and manage the mapped site and Jira project key. Existing connection/setup/archived-project restrictions remain. |
| Project → History | Assignment dates, previous assignee removals, actor and status retained. |
| Project → Settings | Change project name, description, dates, lifetime budget and earlier effort; archive/reactivate with confirmation. Only the owning PM has these controls. |
| Capacity → Workload plan | Select project, weekly/monthly view and range. Each cell displays available, planned, free/over, approved and pending leave explicitly. Other-project commitments remain included and unrelated project names remain aggregated. The overload warning points to actual conflicting periods rather than comparing unrelated period totals. |
| Capacity → Leave forecast | View the existing availability forecast separately from project commitments; gross team availability is not presented as deadline feasibility. |
| Reports & Exports | Date range and project picker; preview with four status totals and a compact employee-level table. Expand Show all report columns for the full original export fields. CSV/Excel use the last successful preview filters and unchanged report definition. Quick downloads stay available. |
| My Timesheet | Entries / Review day shortcuts; clearer Add entry action with unchanged submit workflow. |
| My Leave | Direct Request leave action, existing leave assistant and workflow. |
| Notifications | Recent / Unread filter over the latest 100 notifications; show load errors instead of pretending the inbox is empty. |
| My Profile | Simpler personal account identity and connected-account area. Google and Jira OAuth and calendar sync logic are unchanged. |

## Important how-hours-work rules

- Assignment grants project logging access. It does not grant approval authority. PM can plan hours for eligible assigned people and a tracking-enabled owner. An employee without logs still appears in the planned/effort overview.
- Project lifetime budget is separate from per-employee planned hours. Confirmed effort is prior effort + approved time. Pending and draft are displayed separately. A filled budget bar is not a percent-complete indicator.
- Available = schedule after holidays and approved leave. Pending leave is only a warning. All work commitments count, and free and overallocated hours do not cancel across people or periods.
- Only the employee explicitly submits a timesheet; normal approvers review it. Planning, assignment, milestone and Jira changes do not create actual time entries.
- Active / archived access, project scope, owner-only editing, HR/CHRO authority, and CEO read-only access remain under database update 0027 and server-side role gates.

## Local verification

See `docs/testing/project-manager-ui/` for logs, fixture renders, desktop/mobile screenshots, responsive layout results, and SQL regression output. All screenshots use **synthetic test data**, not production records. The browser layout checks exercise rendered HTML at 1440px, 390px and 320px; they are not signed-in browser end-to-end or accessibility certification tests. Wide operational tables remain horizontally scrollable within their own regions, while report and project effort details become stacked records on small screens.

The TypeScript test suite includes rendered PM project list/detail tabs, assigned names and zero-time members, report scope, capacity view and exports, invalid project choice, archived actions, HR/CEO role controls and missing-data states. The 0027 SQL suite was also rerun locally against a synthetic Supabase schema and PostgreSQL. No new migration or environment variable is added.

## Deployment

1. If you have already deployed `Smart_Time_Leave_Project_Manager_Logic_Fixed.zip` and applied migration `0027_project_manager_planning.sql`, just replace the source with this newer source and redeploy.
2. If 0027 is not applied, first follow `docs/UPDATE-0027-PROJECT-MANAGER.md` (backup/stage, apply migration, run the read-only verification, then deploy). Do not run fixture SQL on production.
3. After deployment test with your PM account: create a disposable project, assign two test employees, plan 25h and 9h/week, inspect team names and planned/approved/pending/draft; check capacity and report filters, milestones, Jira mapping, history and settings. Confirm the project is not accessible from an unrelated PM account and no employee approvals are exposed to PM. Verify personal routes independently.
4. Live Supabase, Vercel and actual provider operations were not touched during this update, per the request for local testing only.

### Final local results

| Check | Result |
|---|---|
| Full Node/TypeScript automated test suite | 392 passed, 0 failed |
| Dedicated PM UI checks | 16 passed, 0 failed (included in 392) |
| Optional visual fixture render | 17 passed including fixture generation |
| PostgreSQL 0027 regression suite | 64 passed, 0 failed |
| Chromium screenshot and page-width checks | 39/39, covering 13 synthetic screen fixtures at three viewport widths; no outer-page horizontal overflow |
| Next.js production build and standalone TypeScript check | Both passed |

No production deployment or live acceptance testing performed.
