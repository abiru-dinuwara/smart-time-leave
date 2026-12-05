# UPDATE 0011 — Policy Decisions Required

None of these rules was implemented in 0011. Each one changes business behaviour that
existing users depend on, so it needs an explicit decision by the organisation. Where
0011 added a **warning or confirmation** (not a block), that is stated. Each entry gives
the current behaviour, the options, and the recommendation.

| ID | Question | Current behaviour (kept) | 0011 mitigation | Recommendation |
|---|---|---|---|---|
| POL-01 | Prohibit recording work that ends later than the current local time on today's date? (BUG-TS-01) | Allowed: today's entries may include a planned end time. | None. | **Preserve current behaviour** until confirmed; if adopted, enforce in `time_entry_daily_rules` with `clock_timestamp()` in the org timezone and allow a small grace period. |
| POL-02 | Require an assigned approver before an account can be activated? (ADM-01) | Accounts may be active without an approver; they see a warning and cannot submit. Routing warnings on People/Hierarchy. | Preflight `no_approver` count reported by 0011. | **Preserve current behaviour** (admins build hierarchies incrementally). |
| POL-03 | Block deactivation/demotion of an approver who has reports or waiting items? (ADM-02) | Allowed after confirmation. | Full impact (reports, waiting leave/timesheets/cancellations/conflicts, owned projects) and required confirmation. | **Preserve current behaviour** with the new confirmation; consider blocking only when waiting items would have no approver. |
| POL-04 | Make project start date and deadline required? (PRJ-01) | Optional. | Supplied dates validated (deadline ≥ start) in app and DB. | **Preserve current behaviour** (legacy projects have no dates). |
| POL-05 | Require planned hours > 0? | 0 allowed (means "not planned"); blank now rejected. | Blank no longer becomes 0. | **Preserve current behaviour.** |
| POL-06 | Restrict time logging to the project's start–deadline range? (PRJ-05) | Not restricted. | None. | **Preserve current behaviour**; if adopted, add to `time_entry_daily_rules` with a grace period for late corrections. |
| POL-07 | Prohibit historical changes to schedules and holidays? (BUG-ST-01, BUG-ST-06) | Allowed. | Impact preview; explicit "historical correction" acknowledgement; audited; applied overrides cannot be deleted; approved leave protected by consumption snapshots. | **Preserve current behaviour** with the acknowledgement (genuine corrections are needed). |
| POL-08 | Automatically recalculate future approved leave when schedules/holidays change? (BUG-ST-04) | Not recalculated; snapshots keep the approved amount. | `leave_schedule_drift()` "Leave to reconcile" list. | **Preserve current behaviour** (silent changes to approved balances are worse); reconcile manually via cancellation/resubmission or operator correction. |
| POL-09 | Prevent reducing an allowance below what employees already used/booked? (BUG-ST-07) | Allowed. | `leave_policy_impact()` lists affected employees; acknowledgement required. | **Preserve current behaviour** with the warning. |
| POL-10 | Introduce a project ownership-transfer workflow? (ADM-07, PRJ-08) | Ownership stays with the former PM; HR/CHRO/CEO can reassign the PM on the project page. | Warning + confirmation when changing a PM who owns active projects. | **Preserve current behaviour**; design a transfer workflow as a separate update. |
| POL-11 | Restrict executive (CHRO/CEO) raw leave/time-entry visibility to aggregates? (SEC-03, SEC-04; related SEC-01) | CHRO/CEO read raw rows organisation-wide (0007–0010 RLS). All members read the profile directory. | `project_hours` narrowed; per-person helpers closed (EXTRA-003). | **Preserve current behaviour** until HR/legal confirm; then replace `profiles_read` with a scoped directory view and narrow executive policies, with a dedicated test pass. |
| POL-12 | Add new mandatory employee fields (e.g. employee number, department, start date)? | Not present. | None (no schema change). | **Preserve current behaviour**; existing accounts would need back-filling first. |
