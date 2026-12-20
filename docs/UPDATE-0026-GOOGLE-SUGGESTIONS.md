# Google suggestions: review fixes and retesting

Based on the uploaded `Smart_Time_Leave_latest_source_2026-12-20.zip`, including updates 0024 and 0025. Existing schedule-refresh and anonymous-access fixes are preserved.

## Problems found and corrected

| Finding | Result after this change |
|---|---|
| Accept used the normal time-entry insert on a submitted day within its 30-minute editing window. The trigger made the new entry submitted immediately. | Suggestions can be accepted only on an editable draft or a day returned for changes. Both the server action and the database enforce this. The database check shares the submission lock. Existing manual-entry editing rules remain in place. |
| An import finishing after disconnect could recreate pending suggestion rows because import did not check for a live connection. | Google and Jira imports require an active connection. Disconnect takes the import lock before removing unaccepted activity and credentials. Accepted entries and other employees' connections remain. |
| Missing configuration or failed database reads hid Suggested entries or appeared as an empty result. | A visible notice directs the employee to Connected accounts. Missing database functions/columns receive an actionable setup error. No secret values are displayed. |
| Work description appeared only inside Edit; an ambiguous quick project picker offered only guessed matches. | The description is visible before Accept. All assigned projects are selectable, with matched candidates first. |
| Source-change warnings omitted the new title/date; accepted cards continued saying draft after submission. | Changed-source details show the available title, date and times. Accepted cards say Added to your timesheet and label their original source interval. Ordinary entries remain the record of the employee's edited worked time. |
| Locked/submitted days could not refresh source changes. | Refresh remains available for reviewing activity on past/current days. Accept and Save are unavailable when draft creation is not allowed. |
| Cancelled events were excluded from skip feedback. Malformed event lists could be read as an empty day. | Cancellation counts appear in feedback; invalid lists/pagination fail without withdrawing existing suggestions. |
| Removing provider configuration also hid Disconnect on an existing connection. | Disconnect remains visible for an existing connection; the server checks the settings needed to complete it. |

## Apply the fix

1. Back up the Supabase database. Check that earlier migrations, including 0024 and 0025, are already applied. Do not rerun the older migrations on an existing installation.
2. Run **only** `supabase/migrations/0026_suggestion_review_guards.sql` as its own SQL Editor run. It replaces five functions and their explicit grants; it does not rewrite time entries, approvals, balances or leave records. Re-running 0026 is safe.
3. Run `supabase/tests/verify_0026_supabase.sql`. All five `ready` values should be true. The second result explains the expected privileges in its comment.
4. Deploy this updated source and refresh both employee and manager sessions.
5. In My Profile, check Google Calendar is connected to E1's intended account. If setup is missing, check the existing server variables `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `GOOGLE_REDIRECT_URI`, `INTEGRATION_TOKEN_ENCRYPTION_KEY` and the Supabase server key. Keep secrets in server settings. The Google redirect must match `/api/integrations/google-calendar/callback` on the deployed origin. Preserve the existing encryption key.

For provider-specific account/consent setup use the existing `docs/UPDATE-0019-GOOGLE-CALENDAR.md` and `docs/UPDATE-0020-JIRA.md`. This patch does not configure Google Cloud, Vercel, Supabase or real account permissions on your behalf.

## Retest the five supplied manual cases

| Supplied case | Retest focus | Live status from this review |
|---|---|---|
| Review and accept a real Google meeting | Use E1's **primary** Google Calendar. Create a completed timed meeting with another attendee, in the company timezone. Choose a recent working day still inside the organisation's backdating window, with a draft/unsubmitted timesheet and PAY assigned. Compare 09:00–10:30, source, description and 90 minutes. Accept, check the draft, then submit separately and inspect M1's queue. | Not executed with real accounts; do not mark Pass from these automated checks. |
| Edit, dismiss, re-import and source changes | Use distinguishable non-overlapping meetings. Save edited actual work; dismiss another; accept a third. Change/cancel that third in Google and refresh the original day. Check warning details, retained worked time and no duplicate entry. Repeat the refresh. | Needs live Google screenshots and tester observation. |
| Overlapping suggestions and approved leave | Use a manual-entry overlap and an approved half-day session. Resolve or dismiss competing source suggestions before saving. Log a corrected interval only if the work actually happened. Check ordinary entries and leave approval. | Local conflict checks pass; the real provider/UI scenario still needs execution. |
| Useful meetings | Compare a completed invited meeting with future/running, declined, cancelled, free and all-day events. An unmatched work title must let E1 choose an assigned project. | Provider fixtures pass; live event selection and clarity need review. |
| Disconnect and personal data | Record an unaccepted card and accepted entry, disconnect E1, then inspect the draft and E2's independent connection. Check normal manager views. A late import must not restore E1's pending rows. | Local isolation/disconnect checks pass; live disconnect and screenshots still need execution. |

If a day is already submitted, use another eligible unsubmitted day for the initial Accept test. A manager-returned day can accept corrections, which still require explicit resubmission. This patch does not reopen reviewed days or bypass the backdating window.

Calendar metadata cannot prove attendance or whether an invited appointment was personal. Meetings with other attendees can still require dismissal after human review. Solo/free appointments, all-day events, declined/cancelled events and unfinished events are filtered by the existing eligibility rules. No project or worked hours are invented for ambiguous activity.

## Validation actually performed

- 363 unit tests passed, including a 90-minute meeting, eligibility filters, project matching, overlap/leave warnings and the new review policy/response-validation checks.
- 298 database assertions passed in PGlite 0.6.3 with the local Supabase authentication stub: suites 0019 (99), 0020 (83), 0022 (58), 0024 (22), 0025 (18) and 0026 (18).
- Before 0026, the new 18-check reproducer had six failures caused by the submitted-day acceptance and post-disconnect import defects. With 0026, all 18 passed.
- TypeScript validation, production Next.js build and shell syntax checks passed.

Evidence and the reproducible embedded database runner are under `docs/testing/suggestions/`. Google/Jira HTTP calls in unit tests use fixtures. Database checks use a local embedded PostgreSQL engine, not the deployed Supabase project. This is not a live OAuth, browser, simultaneous-concurrency stress test, or proof that a tester completed the five manual cases.

The runner interprets the existing suites' psql output/variable directives. It explicitly restores the initial postgres login where PGlite's RESET SESSION AUTHORIZATION differs from normal PostgreSQL. It records test assertions and exits nonzero on a failure. The standard PostgreSQL shell runner also includes 0026 but was not executed here because native PostgreSQL/psql is unavailable.
