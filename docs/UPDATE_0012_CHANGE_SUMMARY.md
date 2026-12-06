# UPDATE 0012 — Change Summary

Baseline: the supplied `smart-time-leave.zip` (git HEAD `bc4d766`). All changes are committed on top of it.

## Database

| File | Change |
|---|---|
| `supabase/migrations/0012_qa_remediation_security_stability.sql` | **New.** One transaction with preflight (requires 0011, refuses a second run). §1 `can_read_project` without the retired Leadership role and `projects_read` that also accepts the row's own `pm_id` (five-day installations only). §2 `set_employee_schedule(…, p_ack_historical)`: the historical acknowledgement and a 10–300 character reason are enforced, and the audit records before / after / reason (the old 8-argument version is dropped). §3 `add_holiday` / `remove_holiday` and a `holidays_history_guard` trigger for past dates. §4 `audit_row_change` (leave-policy entries show old → new and only when changed). §5 EXECUTE revoked on three unused legacy RPCs. Helpers `_require_correction_reason`, `_schedule_text`. No table dropped, no data rewritten. |
| `supabase/migrations/0011_qa_validation_integrity.sql` | Brought in line with the corrected 0011 that was delivered earlier and applied to this deployment: the two fixed `drop function` statements are replaced by loops that drop every old overload of `decide_leave` / `decide_timesheet_day` (fixes error 42883 on databases without the jsonb overload). No other change. On a database that has the jsonb overload, both versions do the same thing. |
| `supabase/rollback/0012_rollback.sql` | **New.** Recovery-only script. Restores the pre-0012 definitions and keeps data. |
| `supabase/tests/93_update_0012_tests.sql` | **New.** 93 checks on the populated upgrade database: BUG-001/002/003, holidays, security, policies, and fixture tests for STLA-014/015/061/087/105/106/112/113/114/122/066. |
| `supabase/tests/94_fresh_install_0012_tests.sql` | **New.** 23 checks on a fresh install with the five-day file (the BUG-001 configuration). |
| `supabase/tests/verify_0012_supabase.sql` | **New.** Read-only preflight and post-check for Supabase. |
| `supabase/tests/run_local_tests.sh` | 0012 on the upgrade path, with a second-run STOP check. Historical fresh suites skip 0012. BUG-001 reproduction at 0011. New fresh-through-0012 path (92 + 94). Rollback / re-apply round trip. |

## Application

| File | Change |
|---|---|
| `src/app/(app)/projects/actions.ts` | Specific messages for a duplicate code and an RLS refusal. Guard against a missing returned row. |
| `src/app/(app)/settings/actions.ts` | `setEmployeeSchedule`: historical determined from the organisation's today. The impact check fails closed. Reason required (10–300) for past dates. `p_ack_historical` passed. `addHoliday` / `deleteHoliday` use the new RPCs with acknowledgement and reason for past dates, with UUID validation. Impact errors are no longer ignored. Leave-policy impact errors are mapped to plain messages. |
| `src/app/(app)/settings/page.tsx` | Allowance rows use `PolicyAllowance`. Holiday form: historical-correction box and reason. Past holidays: reason input and a confirmation dialog labelled as a historical correction. Schedule form: "Note / reason" with the rule explained. |
| `src/components/PolicyAllowance.tsx` | **New** (client). "No annual limit" disables the days box. |
| `src/app/(app)/timesheet/WeekView.tsx` | Week navigation: past weeks and up to 52 weeks ahead (view-only), "Go to week" date picker, exact range heading, notice instead of a silent reset. |
| `src/lib/nav.ts`, `src/components/AppShell.tsx`, `src/app/globals.css` | "My Profile" in the sidebar for all roles and in the account menu. Two CSS lines reuse the existing menu tokens. |
| `src/lib/flash.ts` | Missing-function / schema-cache errors mapped to "needs a database update". |
| `src/lib/supabase/admin-config.ts` | **New.** Pure key detection and diagnostics (precedence, paste clean-up, key kind, empty / absent, project match, similar names, `NEXT_PUBLIC_` exposure), status messages, Supabase Auth error classification, redaction. Never returns values. |
| `src/lib/supabase/admin.ts` | `server-only`. Privileged client created only when the status is ok, with no session / refresh / cookies. `adminDiagnostics()`, live `probeAdminAuth()`, `authErrorMessage()`, safe server logging. `adminAuthConfigured()` kept. |
| `src/app/(app)/people/actions.ts` (account creation) | Status at creation. Approver validated before creation. Specific Supabase errors. Read-back verification. Compensation limited to the new sign-in. Success only after audit. New `testAccountCreationSetup` action. |
| `src/app/(app)/people/PersonForm.tsx` | Show / hide password, active checkbox when creating. |
| `src/app/(app)/people/AccountSetupPanel.tsx` | **New.** Setup panel built from the running deployment and the Test button (admin only). |
| `src/lib/supabase/admin-auth.test.ts` | **New.** Real-SDK checks against a local Auth admin stand-in. |
| `supabase/tests/95_account_provisioning_tests.sql` | **New.** 37 provisioning checks (wired into `run_local_tests.sh`). |
| `scripts/verify-account-creation.mjs` | **New.** Staging check: key, live probe, optional temporary-user round trip including sign-in. |
| `docs/UPDATE_0012_ACCOUNT_CREATION.md` | **New.** Root cause, fix, Vercel setup, verification. |
| `src/app/(app)/people/actions.ts`, `src/app/(app)/people/page.tsx` | Use the new status and messages. |
| `src/lib/update-0012.test.ts` | **New.** Unit checks for the message mapping, key detection / diagnostics and Auth error classification. |

## Configuration and documentation

| File | Change |
|---|---|
| `.env.example` | **New.** Placeholders only, with key precedence and Vercel notes (the README referenced a missing example file). |
| `docs/UPDATE_0012_RELEASE_NOTES.md`, `docs/UPDATE_0012_QA_REPORT.md`, `docs/UPDATE_0012_MIGRATION_GUIDE.md`, `docs/UPDATE_0012_CHANGE_SUMMARY.md`, `docs/UPDATE_0012_ENVIRONMENT_CONFIGURATION.md` | **New.** |
| `README.md` | Migration list through 0012, upgrade note, test command. |

## Not changed

Migrations 0001–0010 and both 0006 files · leave, timesheet and approval logic · RLS on all other tables · roles
and hierarchy rules · visual design · dependencies (`package.json` / `package-lock.json` unchanged).
