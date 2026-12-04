# Smart Time & Leave Assistant UPDATE 0011

This partial corrective release targets stale decisions, schedule-aware leave, work/leave conflicts, validation, and data visibility. The QA register records all 86 audit items. Some changes still need authenticated browser verification, and several independent audit items remain open. See the test report and policy register before planning a rollout.

## Changes

- Leave calculations use effective employee schedules and holidays. An eligible full day consumes one entitlement day. An eligible AM or PM session consumes half a day. Absence minutes reflect the scheduled session. The form previews chosen dates, team clashes and balances for each requested year.
- Approved leave keeps recorded dates, days and minutes. New absence rows carry the approved schedule. For legacy single-year requests the recorded total remains authoritative. Legacy cross-year splits are derived only when stored active records reconcile to the known total and lack historical estimates. Unresolved splits yield unavailable balances and block additional capped bookings for affected years until reconciliation. Review flagged records before rollout.
- Leave and timesheet decisions require a reviewed UUID revision. Timesheet content and revision come from the same query. Approvers must refresh when edits invalidate the reviewed version. Approval uses the current hierarchy and live conflict or entitlement checks.
- Work and leave operations share a transaction lock per employee. A row-trigger mutation may receive a retry error if another workflow owns the lock. Ordinary timesheet mutations check the wall clock after waiting. Conflicts require a real correction or an explicit audited accepted exception.
- Leave policy edits require an explicit unlimited option. Core actions enforce required values and field bounds. People Management shows readiness and ownership warnings. New Auth accounts start inactive and profile activation commits with the creation audit.
- Capacity is scheduled minutes less approved absence for each day, floored at zero. An approved full session or complementary AM and PM bookings leave zero capacity that day. Submitted Today uses tracking-enabled staff with available capacity. Approved project effort counts work entries, separately from absence.

## Files

- Migration: supabase/migrations/0011_qa_validation_integrity.sql. Migrations 0001–0010 are byte-for-byte identical to the supplied source archive.
- Verification: supabase/tests/90_update_0011_qa_tests.sql, 91_concurrency_0011.sh, 92_fresh_install_0011_tests.sql, verify_0011_supabase.sql and run_local_tests.sh.
- Application: Approvals, My Leave, My Timesheet, Projects, Team, People Management, Settings and their dashboard sections. Shared changes are in src/lib/validation.ts, routing.ts and types.ts and src/components/RefreshOnOrgDate.tsx.
- Release docs: the QA register, policy decisions and test results accompany this file.

## Staging and deployment

1. Take and verify a database backup and record the 0010 application revision. Compare migration history to the archive. Run supabase/tests/verify_0011_supabase.sql as a trusted operator. Before migration, its version row will read false. Review the remaining rows for anomalous data, active routing issues and uncertain cross-year leave.
2. Restore a protected copy or use only synthetic data on a disposable staging instance. Apply only supabase/migrations/0011_qa_validation_integrity.sql if the database is already at 0010. For a fresh schema, run all migrations in order and follow the 0008/0009 and 0010 operator instructions. Keep the primary System Administrator identity and password.
3. Deploy the matching app build to that staging instance and run the test checklist. Verify the post-migration check and compare historical approval and audit data. Finish outstanding QA before production approval.
4. For an authorised production rollout, schedule a maintenance window for approval and policy mutations, take a fresh backup, apply 0011 once, then publish the matching application build and run the read-only verification. The older application uses RPC signatures removed by 0011 and cannot continue making approval decisions after migration.
5. If migration fails before commit, PostgreSQL rolls the transaction back. If issues arise after commit, stop writes and assess a tested corrective migration or a backup restore with an explicit plan for intervening writes. Reverting the application alone leaves RPC compatibility broken. Plan and verify recovery on staging before rollout.

An incomplete in-app account should remain inactive. Review that Auth identity and profile together before retrying. If the profile remains in the staged window, the administrator can retry configuration and audit together via admin_finish_account, using the intended profile details. Outside that window, use a trusted operator to reconcile the account and audit record before activation. Use the same account UUID throughout.

## Manual acceptance checklist

- Use disposable accounts for Employee, Team Leader, Project Manager, Manager, HR, CHRO, CEO and System Administrator. Verify the role menus and every permitted approval pair, with current and reassigned approvers.
- Submit and edit a leave request, review it from two browser tabs, approve the current version and request cancellation. Exercise a custom Saturday, both half-day sessions, a holiday, a year boundary and an unavailable historical balance.
- Submit work and edit it before expiry, then test an old review tab, an expired edit, a correction and resubmission. Check backdated redirects, weekly navigation, future read-only dates and a verified work/leave resolution.
- Use People Management to configure and activate an account, assign both executive roles and inspect the creation and role audit. Exercise a failed Auth/profile configuration and a duplicate email.
- Test required, blank, whitespace-only, overlength, missing reference and invalid enum values. Test responsive forms, focus, double submits, local midnight and injected database failure across all relevant routes.
- Compare timesheet submission denominators, approved absence, capacity and project effort against known synthetic records. Confirm that expected directory access and assigned approver names survive the upgrade.

## Known limitations

The isolated PostgreSQL suite uses an Auth stub. Supabase Auth, PostgREST serialization in a running instance, and all eight signed-in browser journeys remain unverified. The register tracks source changes that still lack runtime coverage and remaining implementation work, including complete form value recovery, settings impact previews and full field-level profile privacy. No production changes were applied.
