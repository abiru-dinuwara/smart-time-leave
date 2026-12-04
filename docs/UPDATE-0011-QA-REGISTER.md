# UPDATE 0011 QA register

Baseline from the supplied 0010 source archive. There was no repository checkout. Fixed identifies a delivered correction, with actual verification in the last column and the test report. Some audit IDs describe the same defect.

Audit entries by status — 2 already correct, 1 blocked, 6 deferred, 30 fixed, 12 policy decision required, 35 runtime verification required.

| ID | Finding | Status | Baseline evidence or gap | Change, check or next step |
|---|---|---|---|---|
| BUG-LV-01 | Employee-specific working schedule calculations | Fixed | Validation used organisation working weekdays. | 0011 schedule engine and custom Saturday/Monday cases. |
| BUG-LV-02 | Leave balances and generated leave hours | Fixed | Entitlement and absence used different calculations. | Shared scheduled-leave function. SQL stored absence-minutes check. |
| BUG-LV-03 | Historical leave consumption stability | Fixed | Approved charging used the live calendar. | Persisted schedule and absence data. Single- and cross-year holiday tests. Ambiguous legacy splits are flagged. |
| BUG-LV-04 | Live team clash preview | Runtime Verification Required | Preview covered the next 45 days regardless of selection. | LeaveForm updates its selected-date preview. Authenticated browser path pending. |
| BUG-LV-05 | Future-year leave balance preview | Fixed | The balance UI used only the current year. | preview_leave returns selected years and accounts for pending reservations. SQL future-year and boundary checks. |
| BUG-LV-06 | Leave reason limits | Fixed | Database lacked the application reason limit. | Leave trigger and decision validation. SQL whitespace and length checks. |
| BUG-LV-07 | Zero-hour half-day requests | Fixed | An eligible weekday could count despite a zero-minute session. | Shared engine validates session minutes. SQL zero-AM test. |
| BUG-LV-08 | Team clash counting by identity | Fixed | Clashes counted distinct full names. | Counts distinct profile IDs. SQL same-name and session tests. |
| BUG-TS-01 | Future hours on the current day | Policy Decision Required | Work intervals have no current-day elapsed-time limit. | POL-01. |
| BUG-TS-02 | Stale timesheet approval | Fixed | Timesheet decision accepted no reviewed version. | Mandatory locked revision check. SQL stale/current review and two-session regression. |
| BUG-TS-03 | Unresolved work and leave conflicts | Fixed | Timesheet approval lacked a final overlap check. | Rechecks active conflicts and work. SQL open conflict and accepted exception. |
| BUG-TS-04 | False conflict resolution | Fixed | A correction label could be saved while the overlap persisted. | Direct overlap check before resolution. SQL false correction refused. |
| BUG-TS-05 | Time-tracking-disabled users | Fixed | Submission checked tracking but entry writes did not. | Entry rules enforce tracking. SQL disabled-employee regression. |
| BUG-TS-06 | Database text and break limits | Fixed | Database lacked the application's length and break caps. | Daily rules enforce text and break limits. SQL overlength, whitespace and break tests. |
| BUG-TS-07 | Backdated navigation | Runtime Verification Required | Earlier days always redirected to the correction URL. | Uses date for ordinary backdating and correct for returned work. |
| BUG-TS-08 | Backdated editing window | Runtime Verification Required | Backdated UI excluded submitted days from its editing window. | Timesheet page uses authoritative editable RPC. |
| BUG-TS-09 | Editing deadline concurrency | Fixed | Mutation checked transaction time after waiting. | Wall clock check after the day lock. Two-session deadline test. |
| BUG-TS-10 | Concurrent work and leave operations | Fixed | Work and leave used independent locks. | Per-person work/leave lock. Three targeted races including work versus approval. |
| BUG-TS-11 | Weekly status accuracy | Runtime Verification Required | Weekly badges treated zero work as missing regardless of absence. | WeekView uses workflow, holiday, absence, conflict and future-day states. |
| BUG-TS-12 | Backdating action visibility | Runtime Verification Required | Open links ignored real date eligibility. | WeekView uses database editability and labels history as View. |
| BUG-TS-13 | Weekly navigation | Runtime Verification Required | WeekView always opened the present week. | Added previous, current and next week with exact date range. |
| BUG-FM-01 | Blank leave allowance becomes unlimited | Fixed | Blank allowance mapped to NULL. | Explicit Unlimited and atomic validation. SQL missing-choice, zero and unlimited checks. |
| BUG-FM-02 | Blank numeric fields become zero | Runtime Verification Required | Blank backdating parsed as zero. | Settings action checks raw value. |
| BUG-FM-03 | Blank organisation name | Fixed | Blank organisation name used a default. | Database and action refuse it. SQL regression. |
| BUG-FM-04 | Invalid project status | Runtime Verification Required | Invalid project status silently became active. | Action validates supported values. Database status constraint predates 0011. |
| BUG-FM-05 | Invalid leave action intent | Runtime Verification Required | A non-draft parameter became submission. | Explicit intents checked against current state. |
| BUG-FM-06 | Silent input truncation | Runtime Verification Required | Several actions silently cut input. | Action length checks prevent truncation in identified mutations. |
| BUG-FM-07 | Database errors displayed as empty results | Deferred | Various failed queries produced empty results. | Core routes now surface errors. Full route-level failure injection remains. |
| ADM-01 | Account readiness | Runtime Verification Required | Staged provisioning allowed users without approvers. | People form warns when activating without an approver. POL-02. |
| ADM-02 | Approver deactivation and demotion | Runtime Verification Required | 0010 showed dependent counts without confirmation. | Confirm dialog added; existing impact counts include pending leave, time and cancellations. Unresolved-conflict impact still needs coverage. POL-03. |
| ADM-03 | Exact email uniqueness | Fixed | Email lookup used ILIKE. | Normalised exact match. SQL test covers wildcard characters and case. Auth integration pending. |
| ADM-04 | Authentication and profile provisioning consistency | Runtime Verification Required | Account creation could leave a default active profile after configuration failed. | Initially inactive staged profile. SQL verifies rollback and recovery. Live Auth integration pending. |
| ADM-05 | Administrative audit failures | Fixed | Account creation ignored failed audit RPCs. | Activation and creation audit commit together. SQL asserts both. |
| ADM-06 | Time tracking after role changes | Runtime Verification Required | Exempt-to-tracking role change inherited the checkbox default. | Requires intentional tracking choice in PersonForm. |
| ADM-07 | Project ownership and role changes | Runtime Verification Required | Role changes could strand project owners without warning. | Lists owned projects and confirms changes. POL-10. |
| APR-01 | Mandatory leave approval content verification | Fixed | 0010 accepted omitted or null reviewed leave content. | Only mandatory revision signatures remain. Same SQL leave checks as BUG-LV entries. |
| APR-02 | Timesheet stale-content protection | Fixed | Timesheet decision lacked reviewed content. | Same root cause as BUG-TS-02. |
| APR-03 | Unresolved conflict protection | Fixed | Approvals ignored unresolved conflicts. | Same root cause as BUG-TS-03. |
| APR-04 | Actual correction verification | Fixed | Correction was accepted without verification. | Same root cause as BUG-TS-04. |
| APR-05 | Decision note validation | Fixed | Actions truncated notes and RPCs lacked a matching cap. | Rejects overlength notes. SQL check for leave decision. |
| APR-06 | Revalidate leave before approval | Fixed | Leave decision trusted stored duration. | Rechecks schedule, overlap, balance and digest. SQL equal-days schedule-change case. |
| BUG-ST-01 | Historical schedule effective dates | Policy Decision Required | Effective-dated corrections are allowed. | POL-07. Approved leave snapshots preserve known consumption. |
| BUG-ST-02 | Historical schedule deletion | Policy Decision Required | Deletions may correct historical overrides. | POL-07. Approved leave accounting uses stored data. |
| BUG-ST-03 | Nominal hours and actual working hours | Already Correct | Working schedules already provided exact minutes. | Nominal settings field remains separate. Leave and capacity reuse minute data. |
| BUG-ST-04 | Approved leave and changed schedules | Policy Decision Required | Schedule changes can affect future approved leave. | POL-08. Automated list of affected approved requests remains pending. |
| BUG-ST-05 | CEO/Admin schedule restrictions | Runtime Verification Required | Schedule mutation allowed any active profile. | 0011 rejects CEO and System Administrator. Role-specific runtime check pending. |
| BUG-ST-06 | Historical holiday changes | Policy Decision Required | Authorised staff may correct past holidays. | POL-07. SQL snapshot tested after holiday change. |
| BUG-ST-07 | Leave policy reductions | Policy Decision Required | Existing caps can be lowered below usage. | POL-09. Quantified impact preview remains pending. |
| PRJ-01 | Required project dates | Policy Decision Required | Project dates are optional. | POL-04. |
| PRJ-02 | Planned hours blank handling | Policy Decision Required | Blank project hours use the zero default. | POL-05. |
| PRJ-03 | Project date consistency | Fixed | Database allowed reversed dates. | Project guard and SQL reversed-date check. |
| PRJ-04 | Project name validation | Fixed | Project names could be truncated or empty via API. | Explicit bounds. SQL blank-name test. |
| PRJ-05 | Project dates versus work dates | Policy Decision Required | Work logging uses assignment and project status. | POL-06. |
| PRJ-06 | Invalid project status | Runtime Verification Required | Invalid status defaulted to active. | Same root cause as BUG-FM-04. |
| PRJ-07 | Project effort data access | Fixed | Project effort was accessible across active accounts. | Scopes project totals by ownership, authorised management or personal work. Authenticated page coverage pending. |
| PRJ-08 | Project ownership after role changes | Policy Decision Required | PM role changes retain existing ownership. | Warning under ADM-07. Transfer policy POL-10. |
| BUG-DB-01 | Half-day leave displayed as full-day absence | Runtime Verification Required | Manager view treated date coverage as full absence. | Uses schedule-aware availability. Combined-session SQL case and browser follow-up. |
| BUG-DB-02 | Weekly work targets ignore leave | Runtime Verification Required | Weekly work targets were gross scheduled hours. | Capacity now reports schedule, leave and requirement. Remaining work is not displayed uniformly. |
| BUG-DB-03 | Incorrect Submitted Today denominator | Runtime Verification Required | Submitted Today counted all tracking-enabled employees. | Denominator uses remaining daily capacity. |
| BUG-DB-04 | Combined AM and PM leave | Fixed | Availability recognised only a full booking as full absence. | Combined sessions and zero availability recognised. SQL AM + PM. |
| BUG-DB-05 | Tracking-disabled employees excluded from availability | Fixed | Manager Team filtered out tracking-disabled reports. | Filter removed. SQL verifies base availability scope. |
| BUG-DB-06 | Organisation absence statistics | Runtime Verification Required | Organisation overview treated any leave as absence. | Full/partial counts and available minutes from team_availability. |
| BUG-DB-07 | Unlimited leave displayed as zero | Runtime Verification Required | Dashboard rendered unlimited as zero. | Personal and Leave distinguish unlimited, zero and unavailable. |
| BUG-DB-08 | Outdated role messages | Runtime Verification Required | Some guidance told users to ask HR/CHRO for technical assignments. | Updated Team copy. Full route copy verification pending. |
| BUG-DB-09 | Missing assigned approver name | Runtime Verification Required | Approver name lookup depended on filtered people list. | Independent lookup of actual approver IDs. |
| SEC-01 | Broad profile data access | Deferred | Active employees had whole-directory access. | Employee/Team Leader reads scoped to self, current approver and history. Further field-level privacy for other roles needs compatibility testing. |
| SEC-02 | Project aggregate access | Fixed | Project aggregate boundaries were overly broad. | Same root cause as PRJ-07. |
| SEC-03 | Executive raw leave access | Policy Decision Required | Executive raw leave access reflects the current role policy. | POL-11. |
| SEC-04 | Executive raw time-entry access | Policy Decision Required | Executive raw time access reflects the current role policy. | POL-11. |
| SEC-05 | Database field limits | Deferred | Several write paths accepted values beyond UI limits. | Major fields hardened. Complete write-surface verification remains. |
| SEC-06 | Direct API validation | Deferred | Optional expected content and unchecked corrections existed. | Mandatory revisions and conflict verification delivered. Complete direct-API review remains. |
| UX-01 | Prevent selection of invalid dates wherever practical | Runtime Verification Required | Date limits existed on key fields only. | Core pickers and authoritative checks. Full browser cases pending. |
| UX-02 | Inline validation for required fields | Runtime Verification Required | Plain forms use redirect notices, while core forms have inline errors. | Core leave/time validation preserved. Broader inline coverage pending. |
| UX-03 | Focus the first invalid field | Runtime Verification Required | Forms did not focus the first invalid input. | Leave and Time focus the invalid control. |
| UX-04 | Preserve entered values after validation errors | Deferred | Plain redirect forms can lose failed input. | Core workflow values persist. Full form-state extension remains. |
| UX-05 | Preview requested working leave days | Runtime Verification Required | Live working-day preview was absent. | Selected days displayed using preview_leave. SQL checks. |
| UX-06 | Preview leave balance after request | Runtime Verification Required | Projected balance for selected years was absent. | Per-year allocation, used, pending, proposed and remaining. |
| UX-07 | Identify holidays and non-working dates | Runtime Verification Required | Some holiday/non-working states were ambiguous. | Weekly labels and no-scheduled-time feedback. Date-picker day decoration remains pending. |
| UX-08 | Preview net worked hours before saving | Runtime Verification Required | EntryForm lacked a net work preview. | Elapsed minutes less submitted break. |
| UX-09 | Remove or disable actions when editing windows expire | Runtime Verification Required | Older-day action visibility differed from authoritative policy. | Uses editable RPC. Deadline race verified. |
| UX-10 | Confirm consequential settings changes | Runtime Verification Required | Some consequential saves lacked confirmation. | Settings and People Management confirmation added. |
| UX-11 | Prevent duplicate submissions | Already Correct | Core buttons already used pending state. | Duplicate decisions also blocked by locked status. Browser double-click coverage pending. |
| UX-12 | Distinguish empty data from failed data loading | Deferred | Some routes showed empty data after a failed query. | Same root cause as BUG-FM-07. |
| UX-13 | Display accurate success messages after committed changes | Runtime Verification Required | Provisioning ignored an audit failure. | Activation and audit are atomic; remaining success paths need full testing. |
| UX-14 | Verify mobile form validation and navigation | Blocked | Authenticated mobile workflow verification requires a disposable Supabase Auth/API instance. | Unauthenticated browser checks are recorded separately. |
| UX-15 | Refresh date-sensitive restrictions across local midnight | Runtime Verification Required | Long-lived views did not refresh organisation-local date restrictions. | Refreshes across date change and on visibility change. Midnight browser regression pending. |

## Additional findings

- EXTRA-001. Direct policy table updates bypassed the atomic policy RPC. Application roles now write policies only through that RPC.
- EXTRA-002. Removing obsolete approval signatures requires a coordinated schema and app rollout. See the release notes for the staging procedure.

## Continuation checkpoint

Source changes, migration, regression suites, preflight and documentation are complete for the implemented findings. The old migrations are retained byte-for-byte. See the test report for exact results and the release notes for changed paths.

Next, connect a disposable Supabase Auth/API instance and run the eight-role acceptance checklist. Continue with the Deferred rows, including field-level profile privacy for operational roles, general form-state recovery, settings impact previews and route-level failure injection. Add tests for the remaining lock combinations and migration edge cases before production deployment.
