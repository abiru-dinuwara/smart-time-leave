# Local role-workspace QA — 20 December 2026

**Result:** selected automated checks passed. Source and database migration updated; live deployment not tested or changed.

| Check | Result | Scope |
|---|---:|---|
| TypeScript/application automated tests | 405 passed, 0 failed | Includes role navigation for all 8 roles, project/CEO report UI rendering, corrected variance and availability, existing provider and leave logic |
| New 0028 SQL permission assertions | 66 passed, 0 failed | Authenticated synthetic PostgreSQL sessions; direct RPC/RLS access, own vs other scope, former PM role change, HR permissions, CHRO/CEO approval and aggregate reconciliation |
| 0027 SQL historical baseline | 64 passed, 0 failed | Executed before the new migration because the old PM capacity entitlement is intentionally superseded |
| Selected provider/leave/privacy database regressions on final schema | 314 passed, 0 failed | Google, Jira, Jira data reporting, leave/calendar synchronization, schedule refresh, anonymous function access and suggestion review guards |
| Role navigation layouts | 24 passed | 8 role shells × 3 viewport widths |
| Project/HR capacity/CEO report page layouts | 45 passed | 15 real component fixtures × 3 viewport widths |
| Next.js production build (telemetry disabled) | Passed | Local build, no production credentials |
| TypeScript typecheck | Passed | Local static typecheck |

Total: **849 automated app/database assertions passed**, plus **69 responsive checks**. Tests and screenshots are generated from synthetic records. The 64 historical checks are not claims that the old removed PM capacity scope still works.

## Critical business checks

- PM can view their assigned team, dated planned hours, approved/pending/draft effort and accurate signed variance. PM cannot request capacity RPCs or another PM's project report.
- CEO has aggregate project output with no individual names/IDs and cannot access employee reports, raw unrelated timesheets, roster or allocation rows. CEO can decide a pending timesheet of their directly assigned CHRO. Approval reclassifies exactly 60 minutes from pending to approved.
- Manager can read assigned team records and team capacity; unrelated employee profiles and org/project RPCs are denied.
- HR and CHRO retain authorised organisation, project and payroll functionality; decision routing remains assigned. No HR decisions.
- An employee/leader cannot access other employees or executive reports. Admin retains technical account administration but cannot read unrelated business time or project records.
- A previous PM's role downgrade invalidates owner-level roster, work and aggregate permissions.
- Existing Google/Jira suggestion functionality has selected database regression coverage, not a real provider live test.

The database tests ran on a disposable local PostgreSQL instance using the repository's Supabase stub. Real OAuth import, live Supabase authentication/permissions and manual user workflows require staging validation. Layout assertions check page width; they are not a substitute for a human accessibility or usability test. Screenshots under this folder are synthetic fixtures.
