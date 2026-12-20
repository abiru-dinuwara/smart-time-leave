# STLA update 0032 — Workforce business rules and verification
**Source:** Smart_Time_Leave_All_Roles_0031_Fixed(1).zip (unmodified input retained).  
**Scope:** targeted enterprise-logic improvements after a code, schema and workflow review. The supplied master prompt is broader than the code changes in this release; this is not a claim of a complete production audit or full acceptance of every requirement.

## 1. Critical findings and corrections
| Finding in 0031 | Impact | Correction in 0032 |
|---|---|---|
| The existing automatic fixed-budget planner recalculated on project/member edits, but not on leave approvals/cancellations, approved actual work, effective schedules, holidays or employee eligibility. | Previously committed hours could remain stale or over-allocated. | Durable, private per-project replan queue, activated by committed database changes; immediate best-effort bounded post-response processing plus existing daily cron retry. Manual refresh acknowledges the queue revision. |
| Future availability used approval-time absence minutes, even when the working session subsequently changed. | A 4h approved morning could be incorrectly treated as 4h of a newly shortened 3h morning. | New internal `_capacity_leave_minutes` derives future approved absence from effective schedules and leave request dates; past records use stored absence minutes. Payroll, approved leave consumption and historical snapshots are preserved. |
| Approved time for the current planning day did not consume the employee's available planning minutes separately. | The remaining allocation could assume the person still has a full working day. | Replanning subtracts approved work on the planned date alongside leave and other project allocations; project budget remains unchanged. |
| Calendar Busy/attendee metadata does not establish business purpose; explicit private visibility was not excluded. | Employee might incorrectly log personal hours or disclose private details. | Skip Private/Confidential calendar events, clearly warn that all remaining calendar suggestions need human confirmation, tighten code matching boundaries. Explicitly private work can be logged manually. |
| Administrative audit copied the accepted source event title. | Unnecessary calendar metadata in audit. | New acceptance audit detail records confirmed entry ID and date, not the imported title. Existing historical logs are intentionally unchanged. |
| Quarter range was calculated by subtracting 62 days then truncating to month. | Some date combinations produced four months, not three. | Calculate the current and two previous calendar months using UTC month arithmetic. Trend approved hours use the same active-person cohort as the headline. |
| Bulk approval relied on the next scheduled Google sync. | Leave calendar update could be delayed. | Once bulk approvals commit, best-effort Google queue processing is scheduled; existing durable retry remains authoritative. |

## 2. Requirements traceability (module-level)
The original 38-feature backlog and acceptance-criteria document was not included as a separate authoritative attachment. Mapping is to the submitted source, migration history and master-prompt modules, not invented F-number coverage.

| Domain / expected behavior | Existing implementation reviewed | Gap / action | Verification |
|---|---|---|---|
| Effective working days, breaks, holidays, part-time | 0006, 0011, 0012; schedule RPCs | Future capacity now reflects effective schedule; approved snapshots preserved. Org timezone retained. | 106, 114, 115 suites |
| Activity suggestions and human confirmation | 0019, 0020, 0026; Google/Jira services, suggestion engine, card, review guards | Exclude explicit private events, improve project-code boundary and review text; retain manual entry and worklog-vs-activity separation. | TS Google, Jira, suggestion tests; SQL 101,102,108 |
| No duplicate or overlapping time | 0026 acceptance RPC and per-person worktime lock; time-entry rules | Preserve existing checks and accepted/dismissed lifecycle; audit detail minimized. | 101,102,108 and TS warning tests |
| Timesheet submit, revision and approval | 0003, 0006, 0011; daily approval and week bulk action | Preserve existing revision guard and 30-minute editing policy; approved work queues affected plans. | 115 actual-work test, existing 109/111 tests |
| Leave entitlement and cancellation | 0007, 0011 leave consumption snapshots and balance functions; 0018 leave assistant | Preserve approved balances, cancellation and configured allowances; approved/cancelled leave triggers plan refresh. | 104,106,115 |
| Plain-language leave and ambiguity | `src/lib/leave-assist` parser/assist service | Existing clarification and confirmation logic retained, no paid AI service. | TS parser/assistant tests |
| Team clash and work/leave conflict | 0006, 0011 conflicts and team availability; 0028 scoped RPC | Future availability uses effective session length; original approved-work exception workflow preserved. | 106/115; source review |
| Google leave calendar | 0022, 0024 retry/outbox and deterministic event IDs | Preserve normal busy/private blocks and M070 schedule sync; after bulk approval process queued calendar jobs. | 104/106 and mocked TS tests; live API not run |
| Fixed budget, proportional allocation, assignment lifecycle | 0027, 0030, 0031 | Automatic refresh on additional workforce inputs; no budget mutation; capacity capped; historical reservation policy left intact. | 109/113/114/115 |
| Capacity forecasts / reports | 0023,0027,0028 shared SQL helpers | New effective future absence helper shared by planner, forecast, capacity, team availability and utilisation. | 105/114/115 |
| Leadership reporting | 0023,0028 aggregate RPCs, utilisation page | Correct 3-month range and population consistency. No invented billable metadata. | TS utilisation test; SQL 105/111 |
| Role permissions and RLS | 0028, 0029, 0031, permissions.ts, nav.ts | New queue and helper inaccessible to ordinary users; pending flag scoped to project manager and HR/CHRO. | 111/114/115; eight static role shell renderings |
| Reporting/payroll and invalid filters | 0015,0023,0028 report RPCs, report-params | Retain existing approved/pending separation; no changes to payroll calculation or export contracts. | TS CSV/XLSX/report params tests; SQL 105/111 |
| OAuth, credentials and reminders | Existing server-only runtimes, 0019/0020/0022, 0025; Vercel cron routes | New service-only worker uses existing server key and existing reminders cron, no new scheduled job or secrets. | Mocked integrations and privilege checks; live OAuth not run |

## 3. Eight-role permission matrix (existing authoritative hierarchy retained)
Personal timesheet availability also depends on the profile's tracks_time setting. All access is limited to authorised records, not merely menu visibility. The PM must own a project; HR/CHRO can manage authorised organisation projects. CEO has aggregate views and explicitly assigned CHRO approvals. Admin has technical duties and no business approvals by default.

| Role | Own timesheet/leave | Approves | Project planning | Capacity and oversight | Reports and technical functions | New queue flag |
|---|---|---|---|---|---|---|
| Employee | Yes | No | Assigned project access for time only | Own work/leave | Own history | No |
| Team Leader | Yes | No (existing routing) | Own assigned time only | Own workspace | Own history | No |
| Project Manager | Yes | No (existing routing) | Owned projects, assign members, cap/refresh plans, milestones, Jira mappings | Project effort and planning workspace | Owned-project effort | Own managed project |
| Manager | Yes | Assigned Employee/Team Leader/PM requests | No | Direct-report team availability / capacity | Scoped management workspace and review history | No |
| HR | Yes | No under approved hierarchy | Organisation authorised projects | Organisation/project capacity, utilisation | HR/payroll data, leave policies, schedules, holidays, read-only history | Managed project |
| CHRO | Yes | Assigned Manager/HR requests | Organisation authorised projects | Team/org/project capacity, workforce utilisation | HR reports, policies and approval history | Managed project |
| CEO | No | Specifically assigned CHRO | Aggregate project summaries, no mutation | Aggregate utilisation | Executive project effort, CHRO review | No |
| System Administrator | No | No | No | Technical workspace only | Accounts, roles, hierarchy, system settings, technical audit | No |

Do not silently promote the Team Leader or HR to a business approver. Doing so would conflict with the established policy in `routeForRole` and SQL routing functions. Application-level tests for all eight roles and database tests on the queue demonstrate these defined boundaries; no live account sessions were used.

## 4. How the revised workflow works
1. Authorised approval, cancellation, working schedule, holiday, project membership, project budget or relevant profile update commits normally.
2. Database triggers upsert affected project queue rows. Cancelled/rejected pending leave does not consume approved capacity; changing approved leave triggers a refresh. Draft/submitted work is not an approved actual.
3. A bounded server-side post-response nudge processes up to 3 jobs; the existing `/api/cron/reminders` processes up to 12 per invocation. No extra Vercel cron. A manager of a project may still refresh manually.
4. A worker locks one project per RPC, uses the original fixed-budget allocation method and acknowledges only the queue revision read for that run. Later changes remain queued. No external API side effect exists inside the planner.
5. The project Overview / Planned hours tabs show a pending-refresh warning until the affected project is refreshed.
6. Approved leave capacity in the future is derived using the effective session while leave/payroll records retain original approval-time consumption. Example: an originally approved 4h morning becomes a 3h morning for resource forecasting after a schedule change; its stored approved absence record is not rewritten.

The existing 0031 policy reserves the greater of historical planned minutes or approved actual minutes against flexible future planning, and subtracts prior work. The actual-budget summary separately uses original budget minus prior and approved actual. This distinction is retained because the original 0031 regression suite explicitly requires it. Future plans may also be bounded to the existing two-year horizon. The existing project preference model provides weekly caps, not protected future booking locks.

## 5. Deployment instructions
1. Preserve the original 0031 ZIP and back up the target database. Test in a separate staging project.
2. Verify all prior migrations through 0031 are applied. Run only **supabase/migrations/0032_enterprise_business_rules.sql** in the Supabase SQL Editor for an existing 0031 database. It is additive, preserves source records, and schedules existing active projects for refresh.
3. Run **supabase/tests/verify_0032_supabase.sql** (read-only) to check functions, RLS and grants. Do not run the local fixture tests against Supabase.
4. Deploy the corrected source with the existing environment configuration. The service role key must remain on the server. No third cron job is necessary.
5. Test each role with a dedicated staging account, then approve disposable future leave, cancel it, change a schedule, and verify the project's pending indicator and recomputed planned hours. Verify the cron JSON includes `projectPlans`. Verify Google and Jira with authorised test connections.
6. If the worker fails, the queue remains pending. Check server logs and migration/service-key setup; use the authorised Refresh plan button once resolved. A worker processes queued projects in bounded batches, so high-volume changes may require subsequent runs.

Do not apply previous migrations again unnecessarily. No live database or deployment was changed during this work.

## 6. Local test evidence and qualifications
- TypeScript check completed successfully using the installed dependencies.
- 414 TypeScript/UI tests passed (includes one optional test generating all eight static role navigation HTML files; normal suite 413).
- 616 assertions passed across 14 sequential embedded PostgreSQL test scripts, including 34 new 0032 assertions. PGlite is a local PostgreSQL WASM database, not a live Supabase project.
- Existing native `psql` test runner is extended through 0032. The container lacked native PostgreSQL/psql. Suite 107 was attempted but embedded PostgreSQL did not restore session authorization after RESET; the native counterpart remains unverified. Native two-connection concurrency scripts, historical upgrade/rollback suites and browser sign-in/E2E testing were not run.
- Production webpack build completed. No lint command is configured in package.json.
- Source tests use mocked calendar/Jira HTTP responses; actual OAuth, live external event delivery, Vercel production scheduler and production data were not tested.
- Logs in docs/testing/0032 are outputs from the local runs, not invented manual evidence.

## 7. Remaining policy / implementation work
The following items from the master prompt are not fully delivered or need an explicit policy decision:
- Separate employee time zones; current timesheets and integrations consistently use the organisation time zone.
- Billing category and billable/non-billable KPIs: the current project/time-entry schema does not define authoritative billable/internal classifications. Do not assume all logged project time is billable or fabricate historical classifications.
- Protected/locked future allocations and separately versioned planning baseline: current automatic planner retains historical plan rows and weekly preferences, but has no independent protected booking state.
- Changing the existing 30-minute submitted-entry policy or approval routing would change established requirements. Retained; an authorised operator policy review is required.
- Reconciliation of historic schedule changes and newly working days in existing approved leave ranges: forecast derives current availability; original approval-time entitlement, timesheet absence snapshots and existing leave calendar job records are intentionally not rewritten. Staging should test new-day calendar behaviour before making policy changes.
- Company-specific staffing thresholds, configurable accrual models, full live browser E2E, formal mapping to the 38 acceptance criteria, and native concurrent transaction tests remain outstanding.
- Worker/provider requests are bounded and retryable, not guaranteed immediately. Daily cron is a fallback, not a real-time SLA. Multiple projects competing for scarce resources retain first-committed allocation behaviour; there is no organisation-wide optimization solver.

This release improves actual implemented business logic rather than declaring every industry benchmark feature complete.

## 8. Requested edge-case register
"Local" means covered by a test run in the isolated environment (not a live manual test). "Mocked" means provider HTTP was simulated. "Partial" is a narrower test or source review; not a full end-to-end result. All live manual cases are Not Run.

| # | Requested edge case | Local status | Evidence / limitation |
|---:|---|---|---|
| 1 | Google/Jira overlap | Local | 102, suggestions/warnings tests |
| 2 | Duplicate acceptance | Local | 101, 102 acceptance guards |
| 3 | Private/personal events | Mocked | New Private/Confidential tests; other ambiguous calendar events require employee review |
| 4 | Employee without integrations | Partial | Manual workflow exists and is used by SQL fixture employees; no browser session |
| 5 | Incorrect mapping | Local | 101/102 and project matching tests |
| 6 | Insufficient leave balance | Partial | Leave policy source reviewed; dedicated native allowance suite not executed this turn |
| 7 | Simultaneous leave requests | Not run | Native multi-connection concurrency required |
| 8 | Simultaneous approvals | Not run | Native multi-connection concurrency required |
| 9 | Duplicate leave approval | Partial | Calendar jobs/idempotency tested; duplicate approval RPC under simultaneous calls not tested |
| 10 | Morning half-day | Local | 104,106,115 |
| 11 | Afternoon half-day | Local | 104,106 |
| 12 | Approved cancellation | Local | 104,105,115 |
| 13 | Schedule change after sync | Local / mocked | 106,115; no Google live account |
| 14 | Calendar retry | Local / mocked | 104 and leave-calendar/leave-events tests |
| 15 | Revoked or expired OAuth | Mocked | Google/Jira service tests; 101/102/104 |
| 16 | Approved leave conflicting with draft work | Partial | 101/102/108 and source guards; full browser correction not run |
| 17 | Already approved work conflict | Partial | Existing authorised exception/repair flow preserved; dedicated E2E not executed |
| 18 | Timesheet approval and correction | Partial | 109 and 115 approval, existing revision/state guards reviewed; complete correction E2E not run |
| 19 | Add employee to fixed budget | Local | 114 |
| 20 | Remove employee | Local | 114 |
| 21 | Budget changes | Partial | 0031 triggers and planning reconciliation tested; explicit budget edit browser workflow not run |
| 22 | Over-allocation across projects | Local | 105/114 and capacity-plan tests |
| 23 | Insufficient capacity | Local | 114 short deadline, 115 leave/holiday |
| 24 | Zero capacity utilisation | Local | capacity-plan tests |
| 25 | Holidays and non-working days | Local | 105/114/115 |
| 26 | Part-time employees | Local | 105/114, capacity-plan unit tests |
| 27 | Cross-role access | Local | 111/114/115 and role-workspace tests |
| 28 | Direct unauthorised API | Partial | Database grants/RLS/RPC checks; native session-user suite 107 and live HTTP not completed |
| 29 | Invalid report filters | Local | report-params tests |
| 30 | Payroll/project report consistency | Local | 105/111/114/115; browser downloads not exercised |
| 31 | Repeated allocation calculations | Local | 114 repeatedly rebuilds fixed budget; revision and repeat tests in 115 |
| 32 | Concurrent project updates | Not run | Native separate-session tests required |
