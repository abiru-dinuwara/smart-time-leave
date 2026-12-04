# UPDATE 0006 — Core Business Logic & Data Synchronisation — Implementation Plan

Status legend: `[ ]` todo · `[~]` in progress · `[x]` done

## Phase 0 — Discovery & baseline  `[x]`
- Extracted archive to `smart-time-leave/`; verified paths listed in the brief.
- Read migrations 0001–0005, all `src/lib`, components, pages, tests, `globals.css`.
- Baseline regression (`run_local_tests.sh` on throwaway local PostgreSQL 16): **129 pass / 3 fail**.
  - The 3 failures are a pre-existing *date sensitivity* in the seed data, not a code regression:
    today is 2026-12-04, so `test.nmon(1)` resolves to 2026-12-14, which collides with the
    hard-coded legacy leave seed on 2026-12-14/15 (`20_seed_after_0004.sql`). Tests #1, #22, #40
    cascade from that single overlap. Documented; my own suite avoids relative/absolute collisions.
- `npm run typecheck` / `build` baseline: recorded in UPDATE-0006.md once run.

## Key facts that shape the design
- All SECURITY DEFINER functions use `set search_path = ''` and schema-qualify every object.
- Approval routing (0005) is derived in the DB from the requester's role — never from the client.
  Employee/HR/admin → active line manager; manager/pm/leadership → HR. Preserve exactly.
- `time_entries` require a `project_id`; leave must NOT create fake projects. New
  `leave_time_records` table holds system-managed absence minutes instead.
- History tables are append-only (immutable triggers). Keep.
- Dashboards currently use `hours_per_day × 5` (ManagerSection weekTarget) — to be made schedule-aware.
- Minutes are the integer unit everywhere (entryMinutes = end-start-break).

## Phase 1 — Migration `supabase/migrations/0006_core_time_leave_sync.sql`  `[x]`
Single transactional migration, additive, idempotent backfills. Sections:
1. Working-schedule columns on `org_settings` (work_days, day_start/end, break_start/end, backdate days) + backfill consistent with current `hours_per_day`.
2. `employee_work_schedules` (effective-dated per-employee overrides) + RLS.
3. Schedule engine functions: `get_employee_work_schedule`, `is_work_day`,
   `employee_working_minutes[_between]`, `employee_session_minutes`, `employee_leave_minutes`,
   `employee_available_minutes`.
4. Backdating: `timesheet_date_open` shared rule; rewire `timesheet_day_editable`,
   `time_entry_daily_rules`, `submit_timesheet_day`.
5. `leave_time_records` + `sync_leave_time_records` / `revoke_leave_time_records` + RLS; wire into `decide_leave`.
6. `time_leave_conflicts` + detection (sync-side + entry-trigger side) + `resolve_time_leave_conflict`; conflict-aware entry rules (Scenarios A–D).
7. `leave_cancellation_requests` + `request_leave_cancellation` / `decide_leave_cancellation` + RLS.
8. Cross-year balance: `_leave_days_in_year`, rewrite `_leave_balance`, per-year submission check.
9. Team clash + availability RPCs: `team_leave_clash`, `team_availability` (authorisation enforced).
10. Reconciliation view/function `leave_sync_report`.
11. Historical backfill of `leave_time_records` for existing approved leave (flagged where schedule unknown).
12. Indexes, grants/revokes, `notify pgrst`.

## Phase 2 — DB tests & verify  `[x]`
- `supabase/tests/50_update_0006_tests.sql` (≥50 cases from the brief's list).
- `supabase/tests/verify_0006_supabase.sql` (read-only).
- Extend `run_local_tests.sh` to load 0006 + new seed/tests. Keep 0005 suite intact.

## Phase 3 — Frontend  `[x]`
- `types.ts`: schedule, leave-time, conflict, cancellation, clash types.
- Settings: working-schedule + backdating configuration (admin), server+DB validated.
- Timesheet: Today / **Week** / History tabs; backdated date selection within policy; conflict badges.
- Leave: team clash preview; requested-impact; **Request cancellation** for eligible approved leave + status.
- Approvals: cancellation-request queue + conflict surfacing; counts/badges stay accurate.
- Team: schedule-aware availability states (full/AM/PM/holiday/non-working/pending/conflict).
- Dashboards: schedule-aware metrics; separate work vs leave vs pending vs conflict; projects exclude leave (already true).

## Phase 4 — typecheck, build, docs, packaging  `[x]`
- `npm run typecheck`, `npm run build` (report actual results).
- `docs/UPDATE-0006.md`, README update, root `CLAUDE.md`.
- `smart-time-leave-update-0006.zip` (exclude node_modules/.next/secrets).

## Conservative policy defaults (preserve existing behaviour)
- `timesheet_backdate_days = 0` → today-only, exactly as 0005.
- Schedule defaults Mon–Fri, 09:00–18:00 with 13:00–14:00 break, backfilled so scheduled
  minutes = `hours_per_day × 60` (no silent change to the working-hour total).
- Approved-leave cancellation limited to **future** approved leave in 0006 (documented).
- Team clash is a **warning**, never an automatic rejection.
