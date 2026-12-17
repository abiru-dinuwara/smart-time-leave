# Update 0023 — Capacity planning, HR & payroll exports, leadership utilisation

Three features, all built on the numbers the application already holds: working schedules, company
holidays, approved leave, approved timesheets and project teams. One new kind of business data is
introduced — **planned work** (hours a week per person per project) — because nothing in the system
recorded a plan before.

## 1. Future team capacity planning — `/capacity`, tab **Plan**

A matrix: one row per person, one column per week or month.

| Colour | Label | Meaning |
|---|---|---|
| Green | Has room / No planned work | Planned work fits in the available time |
| Amber | Nearly full | 85% or more of the available time is planned |
| Red | Overallocated | More is planned than the person has available |
| Blue | On leave | Every scheduled minute that period is approved leave |
| Grey | Non-working | No scheduled working time (weekend, holiday, part-time day off) |

Every cell carries the words as well as the colour, and a full sentence for screen readers
("Ann, week of 21 Dec: Overallocated. 24 h available of 32 h scheduled, 8 h approved leave,
30 h planned (125%), 6 h more planned than available"). Managers see their team, Project Managers
their project's team, HR and leadership the whole organisation — exactly the scopes that already
existed in update 0015.

Planned work is managed on the project page (**Planned work**): choose a team member, a period and
hours a week. The hours are spread over that person's **own** working days, so a holiday, a weekend
or a part-time day off plans nothing. Approved leave does **not** reduce a plan — that is precisely
how an overallocation becomes visible.

### The calculation rules (one source of truth)

```
scheduled   effective working minutes (personal schedule, overrides; holidays excluded)
leave       approved leave minutes, capped at the scheduled minutes of that day
available   scheduled − leave                     (never negative)
planned     allocated minutes from project plans
remaining   available − planned                   (may be negative)
over        max(0, planned − available)
allocation  planned ÷ available × 100             (— when nothing is available)
utilisation approved worked ÷ available × 100     (— when nothing is available)
```

Pending leave is **never** deducted anywhere; it is shown as a risk (⧗). When cells are added up,
overallocation is summed, never recalculated from the totals: one person's spare time cannot absorb
another's overload, and next week's spare time cannot absorb this week's.

The rules live in `src/lib/capacity-plan.ts` and in `public.capacity_plan()`. The matrix, the
leadership dashboard and the payroll export all read them, so the same number cannot differ between
two screens.

## 2. HR & payroll exports — `/reports`, **Build a report**

Choose a report, set the filters, **preview** the first 25 rows, then download **CSV** or **Excel**.
The preview and both downloads call the same database function with the same validated filters.

| Report | Who | Filters |
|---|---|---|
| Timesheet report | HR, CHRO | dates, status, department, project, employee |
| Approved leave report | HR, CHRO | dates, leave type, department, employee |
| Leave balance report | HR, CHRO | year |
| Monthly payroll summary | HR, CHRO | dates, department |
| Attendance report | HR, CHRO | dates, department, employee |
| Project effort: planned vs actual | PM (own), HR, CHRO, CEO | dates |

The payroll summary carries: employee number, name, department, team, position, period, scheduled
hours, approved worked hours, paid leave hours, unpaid leave hours, leave days, planned project
hours, hours awaiting approval, and working days with no submitted timesheet. **Approved leave is
never counted as worked hours**, and the application holds no pay rates, so no amounts are
calculated and none are invented. Only `unpaid` leave is marked as not paid, because that is the
only pay rule the system actually knows.

Safety: every report is a SECURITY DEFINER function that checks the role itself and writes an audit
entry; the call runs through the signed-in person's own session; filters are validated server-side;
and text that could be read as a formula (`=`, `+`, `-`, `@`) is written as text in both CSV and
Excel, so no spreadsheet can execute it.

The Excel writer is `src/lib/xlsx.ts` — about 200 lines using Node's own zlib, so the project gained
no new dependency.

## 3. Leadership utilisation — `/insights`

For HR, the CHRO and the CEO. This month, last month, the last three months or the year to date:

* workforce utilisation, available capacity, active employees, overallocated people;
* planned effort against approved actual effort, with the variance;
* leave impact now and over the next 30 days, with pending leave kept separate;
* a utilisation trend per week or month;
* a department comparison.

Utilisation divides **total** approved worked hours by **total** available hours — never an average
of individual percentages — is not capped at 100% (above it is a real signal), and shows "—" rather
than 0% when there is no available time. Draft timesheets, timesheets awaiting approval and
unconfirmed Google Calendar or Jira suggestions are never counted as worked. The page shows totals
only: no names, no leave reasons, no calendar titles, no Jira activity.

## Database

* Migration `supabase/migrations/0023_capacity_planning_reporting.sql` (additive; needs 0015).
* Rollback `supabase/rollback/0023_rollback.sql` — keeps the planned work in
  `project_allocations_0023_saved` and leaves everything from 0015 and earlier untouched.
* New table `project_allocations` with row-level security: the employee sees their own, whoever may
  manage the project sees that project's, HR and leadership see all. Writing goes through
  `set_project_allocation()` / `remove_project_allocation()` only, which refuse overlapping periods
  (so planned hours can never be counted twice) and require the person to be on the project team.
* New indexes: approved time entries by date, active leave records by date and type, pending leave
  by range.

Order on production: back up → apply 0023 only → check privileges → deploy.

## Tests

* `supabase/tests/105_update_0023_tests.sql` — 59 checks: planned-hours spreading (full time, part
  time, holidays, weekends, outside the period), capacity arithmetic, approved leave reducing
  capacity, pending leave not reducing it, cancellation restoring it, monthly buckets, overlapping
  plans refused, non-members refused, role and scope isolation, report contents and filters, audit
  entries, utilisation totals, and that 0015 still works.
* `src/lib/capacity-plan.test.ts` — 12 checks on the formulas themselves (negative capacity, zero
  capacity, double counting, cross-month and cross-year buckets, no averaging of percentages).
* `src/lib/xlsx.test.ts` — 8 checks: a valid archive a spreadsheet reader can open, numbers kept as
  numbers, formula text neutralised, control characters stripped, large sheets.

## Limitations

* Planned work is entered by hand per person per project. Nothing is imported or guessed, and a
  project with no plan simply shows "No planned work".
* A plan is hours **per week**, spread evenly over that person's working days. There is no
  day-by-day plan and no task-level plan.
* Attendance is built from approved timesheet entries. This product has no clock-in device, so
  "first start" and "last end" are the earliest and latest approved entries of that day, nothing more.
* No pay rates, overtime rates or amounts exist anywhere in the system, so the payroll summary stops
  at hours. Approved overtime is not a separate concept in this application; hours above the
  schedule simply appear as worked hours.
* The reports are generated in one request. The ranges are capped (13 months, or 4 months for
  attendance) so a download stays well inside the server's limits; a much larger organisation would
  want streaming.
* The capacity and utilisation pages were tested against a local PostgreSQL copy of the production
  schema with seeded data, and on production against the real (small) data set. They have not been
  profiled against tens of thousands of rows.
