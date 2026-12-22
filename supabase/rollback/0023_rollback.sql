-- =====================================================================
-- Rollback for 0023 — removes capacity planning, the utilisation overview and the new HR reports.
-- STOPS, changing nothing, if 0023 is not applied.
--
--   * The planned work is KEPT as project_allocations_0023_saved (locked: row level security on,
--     no policy, no application privileges), so nothing a project manager entered is lost.
--     Drop that table yourself once you are sure you no longer need it.
--   * Everything from 0015 and earlier is untouched: capacity_forecast, payroll_export,
--     leave_balances_export and project_effort_export keep working exactly as before.
--   * No timesheet, leave, project, schedule or holiday row is changed.
--
-- Deploy the previous application build FIRST (or at the same time): the 0023 build calls these
-- functions, and the Capacity "Plan" tab, the Reports builder and /insights disappear with them.
-- =====================================================================
begin;
do $pre$
begin
  if to_regclass('public.project_allocations') is null then
    raise exception '0023 ROLLBACK STOPPED — nothing was changed. 0023 is not applied.';
  end if;
end $pre$;

drop function if exists public.utilisation_overview(date, date, text);
drop function if exists public.capacity_allocation_breakdown(date, date, text, uuid);
drop function if exists public.capacity_plan(date, date, text, uuid, text);
drop function if exists public.timesheet_export(date, date, text, uuid, text, uuid);
drop function if exists public.leave_export(date, date, text, text, uuid);
drop function if exists public.attendance_export(date, date, text, uuid);
drop function if exists public.payroll_summary_export(date, date, text);
drop function if exists public.report_departments();
drop function if exists public.set_project_allocation(uuid, uuid, date, date, numeric, text, uuid);
drop function if exists public.remove_project_allocation(uuid);
drop function if exists public._allocated_minutes_by_project(uuid, date);
drop function if exists public._allocated_minutes(uuid, date);

-- what the project managers planned is kept aside, never silently thrown away
drop table if exists public.project_allocations_0023_saved;
create table public.project_allocations_0023_saved as select * from public.project_allocations;
alter table public.project_allocations_0023_saved enable row level security;
revoke all on public.project_allocations_0023_saved from public, anon, authenticated;

drop trigger if exists project_allocations_touch on public.project_allocations;
drop table public.project_allocations;
drop function if exists public.project_allocations_touch();

drop index if exists public.time_entries_approved_date_idx;
drop index if exists public.ltr_type_date_idx;
drop index if exists public.leave_requests_pending_range_idx;

insert into public.audit_logs(actor_name, action, detail)
values ('Database operator', 'Update 0023 rolled back',
        'Capacity planning, utilisation overview and the new HR reports removed. Planned work kept in project_allocations_0023_saved.');

commit;
