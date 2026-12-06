# UPDATE 0012 — Release Notes

QA remediation, security hardening and system stability. No new modules, no redesign, no policy changes.

## Fixed

* **Project Managers can create projects again (BUG-001, STLA-095…098).** On databases that applied the five-day
  project-visibility migration, creating a project failed with a row-level-security error: the read policy could
  not see a project in the same statement that created it. The policy now recognises the project's own manager
  directly. The PM-only insert rule and the isolation between PMs are unchanged.
* **CHRO and CEO can see projects** on those databases. They had the Projects menu but saw an empty list, because
  the visibility rule still named the retired Leadership role.
* **Historical corrections need a reason (BUG-002, STLA-093 / 088 / 092).** A working schedule with an effective
  date before today now needs the "This is a historical correction" box **and** a reason of at least 10
  characters. The database enforces this, not only the page. The audit log records who, when, the employee, the
  effective date, the previous and new schedule, the reason and the "historical correction" label. Approved leave
  and approved timesheets are never recalculated.
* **Holidays on past dates** follow the same rule. Adding or removing them needs the acknowledgement and a reason,
  which are audited. Future holidays work as before.
* **Leave allowances (BUG-003, STLA-082 / 084).** Ticking "No annual limit" now disables the days box, so a
  leftover number can no longer make the save fail. If the database is missing a required update, the page says so
  plainly. The audit log now shows the previous and new allowance, and only for types that changed.
* **My Profile for everyone (STLA-026).** Every role can open its own read-only profile from the menu.
* **Timesheet week navigation (STLA-073).** Browse past weeks and up to a year ahead, or jump to the week of any
  date. Future days are view-only. The heading shows the exact date range. A week out of range shows a message
  instead of silently jumping back.
* **In-app account creation (STLA-104 / 108).** The System Administrator creates and configures accounts entirely
  in People Management: name, email, initial password (show / hide), employee number, department, role,
  approver and active status. The approver is checked before anything is created. The saved account is
  verified, and a failed setup removes only the new sign-in. When creation is unavailable, a setup panel shows
  what this deployment actually sees (variable present / empty / wrong kind / wrong project / similar names),
  and **Test setup with Supabase** checks the key live. Values are never shown. See
  `UPDATE_0012_ACCOUNT_CREATION.md`.
* **Clearer messages:** duplicate project codes, account-creation configuration (missing vs. wrong key, never the
  key itself), and actions that need a pending database update.

## Security

* Three unused legacy timesheet functions from the five-day migration can no longer be called by signed-in users.
  One of them let the System Administrator read a person's leave.
* Impact checks for schedules and holidays now **fail closed**: if the check fails, nothing is saved.
* The new functions are not executable by anonymous users. Each checks the HR / CHRO role itself.

## Unchanged (preserved policies)

Account activation without an approver (submissions blocked until one is assigned) · optional project dates and
zero planned hours · future-date timesheet rules and back-dating window · no staffing thresholds or automatic leave
decisions · no recalculation of approved history · approver reassignment rules · historical corrections still allowed.

## Upgrade

Apply `0012_qa_remediation_security_stability.sql` after 0011, then deploy this build. See
`UPDATE_0012_MIGRATION_GUIDE.md`.
