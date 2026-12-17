# A short guide: planning capacity, running reports, reading utilisation

No training needed. Pick the part that matches your role.

---

## Project Manager — plan who works on what

1. Open **Projects**, then your project.
2. Make sure the person is on the **Project team**. (You cannot plan hours for someone who is not.)
3. Scroll to **Planned work** → choose the person, the first and last day, and **hours a week**.
4. Press **Plan this work**.

What happens: those hours now appear as *planned* in the capacity plan. They are spread over that
person's own working days, so weekends, company holidays and part-time days off plan nothing.

Check the result in **Capacity → Plan**, with the project selected. If a cell turns **red**, more is
planned for that person than they have available that week — move some hours, shorten the period, or
plan someone else.

**It never changes anyone's timesheet.** Planning is a forecast, not a time entry.

---

## Manager — see who has time

1. Open **Capacity**. The **Plan** tab opens on the next six weeks of your team.
2. Switch **Period** to Monthly for a longer view, or use **←** and **→** to move.
3. Read the colours, or the words next to them:
   * **Has room** — there is spare time.
   * **Nearly full** — 85% or more is planned.
   * **Overallocated** — more is planned than is available. The cell says how much too much.
   * **On leave** — approved leave for the whole period.
   * **Non-working** — weekend, holiday or a day that person does not work.
4. **⧗** on a cell means leave that is still **pending**. It has not been taken off the available
   hours, because it may still be rejected.

The **Leave forecast** tab is the older week-by-week view and is unchanged.

---

## HR — produce a report for payroll or an audit

1. Open **Reports & Exports** → **Build a report**.
2. Choose the report, set the dates and any filters, press **Preview**.
3. Check the first rows, then **Download CSV** or **Download Excel**.

For a payroll run choose **Monthly payroll summary**, set the dates to last month, and download. You
get scheduled hours, approved worked hours, paid and unpaid leave hours, leave days, planned project
hours and the working days nobody submitted.

Two things to know:
* **Approved leave is never counted as worked hours.** They are separate columns on purpose.
* The system holds **no pay rates**, so it reports hours only. Amounts are calculated in your payroll
  system, not here.

Every payroll, timesheet, leave and attendance download is recorded in the audit log, with who ran it
and for which period.

---

## CEO / CHRO — read the utilisation dashboard

Open **Utilisation**. Choose This month, Last month, Last 3 months or This year.

* **Workforce utilisation** = approved worked hours ÷ available hours, for the whole organisation.
  It is a total, not an average of people's percentages.
* **Available capacity** = scheduled hours − approved leave. Pending leave is not deducted.
* Above **100%** is not an error: more was worked than was scheduled as available. Worth a look.
* A **—** means there was nothing available to divide by, not zero.
* **Planned effort against actual** compares project plans with approved work. A gap is not
  automatically a problem: not every project is planned in hours.

The dashboard shows totals only. Leave reasons, calendar entries and Jira activity never appear.

---

## Common questions

**Why does someone show as overallocated when they are on leave?**
That is the point. The plan still says 20 hours; the leave means only 8 are available. Either
re-plan the work or accept that it moves.

**Why did the planned hours drop in a week with a holiday?**
Hours are spread over actual working days. A holiday is not one, so that week plans less.

**Can a manager see an employee's leave reason anywhere in these screens?**
No. Capacity, utilisation and the reports work with hours and dates only.

**Someone left the project. Do their planned hours disappear?**
Removing someone from the team does not delete the plan; remove the planned work on the project page
if it should no longer count.
