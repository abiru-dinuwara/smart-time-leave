-- =====================================================================
-- UPDATE 0023 — CAPACITY PLANNING, HR & PAYROLL EXPORTS, LEADERSHIP UTILISATION
-- Run this file ON ITS OWN, after 0022. Additive: no table is dropped, no existing row is
-- changed, and every existing function keeps working exactly as before (capacity_forecast,
-- payroll_export, leave_balances_export and project_effort_export are untouched).
--
-- WHAT CHANGES
--   1. project_allocations — the planned effort of one person on one project for a period,
--      as hours per week. This is the ONLY new business data; it extends the existing
--      project_members assignment model instead of replacing it.
--   2. capacity_plan() / capacity_allocation_breakdown() — scheduled, approved leave, pending
--      leave, available, planned and remaining minutes per person per week or month.
--   3. utilisation_overview() — organisation KPIs, trend and department comparison for
--      leadership, built from the same numbers (totals only, never a leave reason).
--   4. timesheet_export(), leave_export(), attendance_export() — HR reporting, audited.
--   5. Indexes for the new queries.
--
-- CALCULATION RULES (the single source of truth for every screen and export)
--   scheduled  = the employee's effective working minutes (schedule + overrides), holidays excluded
--   leave      = approved leave minutes, capped at the scheduled minutes of that day
--   available  = scheduled - leave                                  (never negative)
--   planned    = sum of the employee's allocations on that day      (see _allocated_minutes)
--   remaining  = available - planned                                (may be negative)
--   over       = greatest(0, planned - available)
--   pending leave is reported separately and NEVER deducted: it is a risk, not a loss.
-- Rollback: supabase/rollback/0023_rollback.sql
-- =====================================================================
begin;

do $pre$
begin
  if to_regprocedure('public.capacity_forecast(date,date,text,uuid)') is null
     or to_regprocedure('public.employee_working_minutes(uuid,date)') is null
     or to_regclass('public.project_members') is null then
    raise exception 'UPDATE 0023 STOPPED — nothing was changed. Apply 0015 and the earlier updates first.';
  end if;
  if to_regclass('public.project_allocations') is not null then
    raise exception 'UPDATE 0023 STOPPED — nothing was changed. 0023 has already been applied to this database.';
  end if;
end $pre$;

-- =====================================================================
-- 1. Planned effort per person per project
-- =====================================================================
create table public.project_allocations (
  id             uuid primary key default gen_random_uuid(),
  project_id     uuid not null references public.projects(id) on delete cascade,
  employee_id    uuid not null references public.profiles(id) on delete cascade,
  from_date      date not null,
  to_date        date not null,
  hours_per_week numeric(5,2) not null check (hours_per_week > 0 and hours_per_week <= 80),
  note           text not null default '' check (char_length(note) <= 200),
  created_by     uuid references public.profiles(id) on delete set null,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  constraint project_allocations_range_chk check (to_date >= from_date),
  constraint project_allocations_length_chk check (to_date - from_date <= 730)
);
create index project_allocations_employee_idx on public.project_allocations(employee_id, from_date, to_date);
create index project_allocations_project_idx  on public.project_allocations(project_id, from_date);

alter table public.project_allocations enable row level security;
revoke all on public.project_allocations from public, anon, authenticated;
grant select on public.project_allocations to authenticated;
grant select, insert, update, delete on public.project_allocations to service_role;
-- Read: the employee themself, whoever may manage that project (its PM, HR, administrators)
-- and leadership. Writing goes through the functions below only.
create policy project_allocations_read on public.project_allocations for select to authenticated
  using (employee_id = auth.uid() or public.can_manage_project(project_id) or public.is_role('hr', 'chro', 'ceo'));

create or replace function public.project_allocations_touch() returns trigger
language plpgsql set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;
create trigger project_allocations_touch before update on public.project_allocations
  for each row execute function public.project_allocations_touch();

-- Create or change one allocation. Overlapping periods for the same person on the same project
-- are refused, so planned hours can never be counted twice.
create or replace function public.set_project_allocation(
  p_project uuid, p_employee uuid, p_from date, p_to date, p_hours numeric,
  p_note text default '', p_id uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); rid uuid; clash record;
begin
  if uid is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not public.can_manage_project(p_project) then
    raise exception 'You can only plan work on projects you manage.';
  end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'The last day must not be before the first day.'; end if;
  if p_to - p_from > 730 then raise exception 'Plan at most two years at a time.'; end if;
  if p_hours is null or p_hours <= 0 or p_hours > 80 then raise exception 'Planned hours per week must be between 0.5 and 80.'; end if;
  if not exists (select 1 from public.project_members m
                  where m.project_id = p_project and m.employee_id = p_employee and m.active) then
    raise exception 'ALLOCATION_NOT_MEMBER: Add the person to the project team first.';
  end if;
  if not exists (select 1 from public.profiles p where p.id = p_employee and p.active and public._has_personal_workflow(p.id)) then
    raise exception 'ALLOCATION_NOT_EMPLOYEE: That person does not keep a timesheet.';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('stl:alloc:' || p_project::text || p_employee::text, 0));
  select a.from_date, a.to_date into clash from public.project_allocations a
   where a.project_id = p_project and a.employee_id = p_employee
     and (p_id is null or a.id <> p_id)
     and a.from_date <= p_to and a.to_date >= p_from
   limit 1;
  if found then
    raise exception 'ALLOCATION_OVERLAP: This person already has planned work on this project from % to %. Change that period instead.', clash.from_date, clash.to_date;
  end if;

  if p_id is null then
    insert into public.project_allocations(project_id, employee_id, from_date, to_date, hours_per_week, note, created_by)
    values (p_project, p_employee, p_from, p_to, p_hours, left(coalesce(p_note, ''), 200), uid)
    returning id into rid;
  else
    update public.project_allocations
       set from_date = p_from, to_date = p_to, hours_per_week = p_hours, note = left(coalesce(p_note, ''), 200)
     where id = p_id and project_id = p_project and employee_id = p_employee
    returning id into rid;
    if rid is null then raise exception 'That planned work no longer exists.'; end if;
  end if;

  insert into public.audit_logs(actor_id, actor_name, action, detail)
  values (uid, (select full_name from public.profiles where id = uid),
          case when p_id is null then 'Project work planned' else 'Project plan changed' end,
          format('%s h/week for %s on %s, %s to %s',
                 p_hours, (select full_name from public.profiles where id = p_employee),
                 (select code from public.projects where id = p_project), p_from, p_to));
  return rid;
end $$;

revoke all on function public.set_project_allocation(uuid, uuid, date, date, numeric, text, uuid) from public, anon;
grant execute on function public.set_project_allocation(uuid, uuid, date, date, numeric, text, uuid) to authenticated;

create or replace function public.remove_project_allocation(p_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); a public.project_allocations;
begin
  if uid is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  select * into a from public.project_allocations where id = p_id for update;
  if not found then return false; end if;
  if not public.can_manage_project(a.project_id) then raise exception 'You can only plan work on projects you manage.'; end if;
  delete from public.project_allocations where id = p_id;
  insert into public.audit_logs(actor_id, actor_name, action, detail)
  values (uid, (select full_name from public.profiles where id = uid), 'Project plan removed',
          format('%s h/week for %s on %s, %s to %s', a.hours_per_week,
                 (select full_name from public.profiles where id = a.employee_id),
                 (select code from public.projects where id = a.project_id), a.from_date, a.to_date));
  return true;
end $$;

revoke all on function public.remove_project_allocation(uuid) from public, anon;
grant execute on function public.remove_project_allocation(uuid) to authenticated;
revoke all on function public.project_allocations_touch() from public, anon, authenticated;

-- =====================================================================
-- 2. The planned minutes of one person on one day
--
-- An allocation of H hours per week is spread over the working days of that person's own
-- schedule: H*60 / (number of working days in their week). A day that is not a working day for
-- them — a weekend, a company holiday, a part-time day off — therefore carries NO planned work,
-- which is why a week with a holiday plans less than a full week. Leave does NOT reduce the plan:
-- that is exactly how an overallocation becomes visible.
-- =====================================================================
create or replace function public._allocated_minutes(p_user uuid, p_date date)
returns integer language plpgsql stable security definer set search_path = '' as $$
declare s public.work_schedule; wd int; total numeric := 0;
begin
  if public.employee_working_minutes(p_user, p_date) <= 0 then return 0; end if;
  s := public.get_employee_work_schedule(p_user, p_date);
  wd := coalesce(array_length(s.work_days, 1), 0);
  if wd = 0 then return 0; end if;
  select coalesce(sum(a.hours_per_week), 0) * 60.0 / wd into total
    from public.project_allocations a
   where a.employee_id = p_user and p_date between a.from_date and a.to_date;
  return round(total)::int;
end $$;
revoke all on function public._allocated_minutes(uuid, date) from public, anon, authenticated;

-- The same, split by project (for the drill-down and the project view).
create or replace function public._allocated_minutes_by_project(p_user uuid, p_date date)
returns table (project_id uuid, minutes integer)
language plpgsql stable security definer set search_path = '' as $$
declare s public.work_schedule; wd int;
begin
  if public.employee_working_minutes(p_user, p_date) <= 0 then return; end if;
  s := public.get_employee_work_schedule(p_user, p_date);
  wd := coalesce(array_length(s.work_days, 1), 0);
  if wd = 0 then return; end if;
  return query
    select a.project_id, round(sum(a.hours_per_week) * 60.0 / wd)::int
      from public.project_allocations a
     where a.employee_id = p_user and p_date between a.from_date and a.to_date
     group by a.project_id;
end $$;
revoke all on function public._allocated_minutes_by_project(uuid, date) from public, anon, authenticated;

-- =====================================================================
-- 3. The capacity plan: one row per person per week or month
-- =====================================================================
create or replace function public.capacity_plan(
  p_from date, p_to date, p_scope text, p_project uuid default null, p_unit text default 'week')
returns table (
  user_id uuid, full_name text, department text, role text, emp_no text,
  bucket_start date, scheduled_minutes integer, leave_minutes integer, pending_minutes integer,
  available_minutes integer, allocated_minutes integer, working_days integer, leave_days numeric)
language plpgsql stable security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  my_role public.app_role;
  unit text := case when p_unit = 'month' then 'month' else 'week' end;
  max_days int := case when p_unit = 'month' then 400 else 120 end;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a valid range.'; end if;
  if p_to - p_from > max_days then
    raise exception 'Choose a shorter range (at most 17 weeks, or 13 months).';
  end if;
  select p.role into my_role from public.profiles p where p.id = me;

  -- the same scope rules as capacity_forecast (update 0015), so nobody sees more than before
  if p_scope = 'team' then
    if my_role not in ('manager', 'chro', 'ceo') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'org' then
    if not public.is_role('hr', 'chro', 'ceo') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'project' then
    if p_project is null or not exists (
         select 1 from public.projects pr
          where pr.id = p_project and (pr.pm_id = me or public.is_role('hr', 'chro', 'ceo'))) then
      raise exception 'Not allowed.';
    end if;
  else
    raise exception 'Unknown scope.';
  end if;

  return query
  with people as (
    select p.id, p.full_name, coalesce(nullif(btrim(p.department), ''), 'Unassigned') as dept,
           p.role::text as r, coalesce(p.emp_no, '') as emp
      from public.profiles p
     where p.active and public._has_personal_workflow(p.id)
       and case p_scope
             when 'team' then public._assigned_approver(p.id) = me
             when 'org'  then true
             else p.id in (select m.employee_id from public.project_members m
                            where m.project_id = p_project and m.active
                           union
                           select pr.pm_id from public.projects pr where pr.id = p_project)
           end
  ),
  days as (
    select pe.id, pe.full_name, pe.dept, pe.r, pe.emp, g::date as d,
           public.employee_working_minutes(pe.id, g::date) as wm,
           public.employee_leave_minutes(pe.id, g::date)   as lm,
           public._allocated_minutes(pe.id, g::date)       as am
      from people pe
      cross join generate_series(p_from, p_to, interval '1 day') g
  ),
  withpend as (
    select x.*,
           coalesce((select sum(public._leave_session_minutes(x.id, x.d, l.half))
                       from public.leave_requests l
                      where l.user_id = x.id and l.status = 'pending'
                        and l.start_date <= x.d and l.end_date >= x.d), 0)::int as pm
      from days x
  )
  select w.id, w.full_name, w.dept, w.r, w.emp,
         date_trunc(unit, w.d)::date,
         sum(w.wm)::int,
         sum(least(w.lm, w.wm))::int,
         sum(least(w.pm, greatest(0, w.wm - w.lm)))::int,
         sum(greatest(0, w.wm - w.lm))::int,
         sum(w.am)::int,
         count(*) filter (where w.wm > 0)::int,
         coalesce(sum(case when w.wm > 0 and w.lm >= w.wm then 1
                           when w.wm > 0 and w.lm > 0 then 0.5 else 0 end), 0)::numeric
    from withpend w
   group by w.id, w.full_name, w.dept, w.r, w.emp, date_trunc(unit, w.d)
   order by 6, 2;
end $$;
revoke all on function public.capacity_plan(date, date, text, uuid, text) from public, anon;
grant execute on function public.capacity_plan(date, date, text, uuid, text) to authenticated;

-- Planned minutes per person per project for a period: the drill-down behind "planned".
create or replace function public.capacity_allocation_breakdown(
  p_from date, p_to date, p_scope text, p_project uuid default null)
returns table (user_id uuid, full_name text, project_id uuid, code text, project_name text, allocated_minutes integer)
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := auth.uid(); my_role public.app_role;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then raise exception 'Choose a valid range.'; end if;
  select p.role into my_role from public.profiles p where p.id = me;
  if p_scope = 'team' then
    if my_role not in ('manager', 'chro', 'ceo') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'org' then
    if not public.is_role('hr', 'chro', 'ceo') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'project' then
    if p_project is null or not exists (
         select 1 from public.projects pr where pr.id = p_project and (pr.pm_id = me or public.is_role('hr', 'chro', 'ceo'))) then
      raise exception 'Not allowed.';
    end if;
  else
    raise exception 'Unknown scope.';
  end if;

  return query
  with people as (
    select p.id, p.full_name from public.profiles p
     where p.active and public._has_personal_workflow(p.id)
       and case p_scope
             when 'team' then public._assigned_approver(p.id) = me
             when 'org'  then true
             else p.id in (select m.employee_id from public.project_members m where m.project_id = p_project and m.active
                           union select pr.pm_id from public.projects pr where pr.id = p_project)
           end
  ),
  spread as (
    select pe.id, pe.full_name, b.project_id, b.minutes
      from people pe
      cross join generate_series(p_from, p_to, interval '1 day') g
      cross join lateral public._allocated_minutes_by_project(pe.id, g::date) b
  )
  select s.id, s.full_name, s.project_id, pr.code, pr.name, sum(s.minutes)::int
    from spread s join public.projects pr on pr.id = s.project_id
   group by s.id, s.full_name, s.project_id, pr.code, pr.name
   having sum(s.minutes) > 0
   order by s.full_name, pr.code;
end $$;
revoke all on function public.capacity_allocation_breakdown(date, date, text, uuid) from public, anon;
grant execute on function public.capacity_allocation_breakdown(date, date, text, uuid) to authenticated;

-- =====================================================================
-- 4. Leadership: one call, totals only
--
-- Utilisation = approved worked minutes / available minutes. Draft and submitted timesheets are
-- NOT counted as worked. The organisation figure divides total worked by total available — it is
-- never an average of individual percentages — and is not capped at 100%, because more than the
-- available time is a real signal (overtime, or something to look into).
-- =====================================================================
create or replace function public.utilisation_overview(p_from date, p_to date, p_unit text default 'week')
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  unit text := case when p_unit = 'month' then 'month' else 'week' end;
  today date := public.org_today();
  res jsonb;
begin
  if auth.uid() is null or not public.is_member() or not public.is_role('hr', 'chro', 'ceo') then
    raise exception 'Only HR and leadership can see the utilisation overview.';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then
    raise exception 'Choose a range of at most 13 months.';
  end if;

  with people as (
    select p.id, coalesce(nullif(btrim(p.department), ''), 'Unassigned') as dept
      from public.profiles p
     where p.active and public._has_personal_workflow(p.id)
  ),
  days as (
    select pe.id, pe.dept, g::date as d,
           public.employee_working_minutes(pe.id, g::date) as wm,
           public.employee_leave_minutes(pe.id, g::date)   as lm,
           public._allocated_minutes(pe.id, g::date)       as am
      from people pe cross join generate_series(p_from, p_to, interval '1 day') g
  ),
  per_person as (
    select d.id, d.dept,
           sum(d.wm)::int                        as scheduled,
           sum(least(d.lm, d.wm))::int           as leave_min,
           sum(greatest(0, d.wm - d.lm))::int    as available,
           sum(d.am)::int                        as planned
      from days d group by d.id, d.dept
  ),
  worked as (
    select t.user_id,
           sum(extract(epoch from (t.end_time - t.start_time)) / 60 - t.break_min)::int as approved_min
      from public.time_entries t
     where t.status = 'approved' and t.work_date between p_from and p_to
     group by t.user_id
  ),
  joined as (
    select pp.*, coalesce(w.approved_min, 0) as worked_min
      from per_person pp left join worked w on w.user_id = pp.id
  ),
  trend_days as (
    select date_trunc(unit, d.d)::date as bucket,
           sum(greatest(0, d.wm - d.lm))::int as available,
           sum(d.wm)::int as scheduled,
           sum(d.am)::int as planned
      from days d group by 1
  ),
  trend_worked as (
    select date_trunc(unit, t.work_date)::date as bucket,
           sum(extract(epoch from (t.end_time - t.start_time)) / 60 - t.break_min)::int as worked
      from public.time_entries t
     where t.status = 'approved' and t.work_date between p_from and p_to
     group by 1
  )
  select jsonb_build_object(
    'from', p_from, 'to', p_to, 'unit', unit, 'today', today,
    'active_employees', (select count(*) from people),
    'scheduled_minutes', (select coalesce(sum(scheduled), 0) from joined),
    'leave_minutes',     (select coalesce(sum(leave_min), 0) from joined),
    'available_minutes', (select coalesce(sum(available), 0) from joined),
    'worked_minutes',    (select coalesce(sum(worked_min), 0) from joined),
    'planned_minutes',   (select coalesce(sum(planned), 0) from joined),
    'overallocated_people', (select count(*) from joined where planned > available),
    'overallocated_minutes', (select coalesce(sum(greatest(0, planned - available)), 0) from joined),
    'people_without_plan', (select count(*) from joined where planned = 0),
    'by_department', coalesce((
      select jsonb_agg(jsonb_build_object(
               'department', dept, 'people', people_n, 'scheduled', scheduled, 'available', available,
               'worked', worked_min, 'planned', planned, 'leave', leave_min)
             order by available desc, dept)
        from (select dept, count(*) as people_n, sum(scheduled) as scheduled, sum(available) as available,
                     sum(worked_min) as worked_min, sum(planned) as planned, sum(leave_min) as leave_min
                from joined group by dept) x), '[]'::jsonb),
    'trend', coalesce((
      select jsonb_agg(jsonb_build_object(
               'bucket', td.bucket, 'scheduled', td.scheduled, 'available', td.available,
               'planned', td.planned, 'worked', coalesce(tw.worked, 0))
             order by td.bucket)
        from trend_days td left join trend_worked tw on tw.bucket = td.bucket), '[]'::jsonb),
    'upcoming_leave', coalesce((
      select jsonb_build_object(
               'people', count(distinct r.user_id),
               'minutes', coalesce(sum(r.leave_minutes), 0),
               'days', coalesce(sum(case when r.leave_session = 'full' then 1 else 0.5 end), 0))
        from public.leave_time_records r
        join public.profiles p on p.id = r.user_id and p.active
       where r.status = 'active' and r.work_date >= today and r.work_date <= today + 30), '{}'::jsonb),
    'pending_leave_minutes', coalesce((
      select sum(public._leave_session_minutes(l.user_id, g::date, l.half))::int
        from public.leave_requests l
        join public.profiles p on p.id = l.user_id and p.active
        cross join generate_series(greatest(l.start_date, p_from), least(l.end_date, p_to), interval '1 day') g
       where l.status = 'pending'), 0),
    'timesheets_waiting', (select count(*) from public.daily_timesheets s
                            where s.status = 'submitted' and s.work_date between p_from and p_to)
  ) into res;
  return res;
end $$;
revoke all on function public.utilisation_overview(date, date, text) from public, anon;
grant execute on function public.utilisation_overview(date, date, text) to authenticated;

-- =====================================================================
-- 5. HR reporting exports (audited; totals and approved facts only)
-- =====================================================================

-- Approved (or other status) timesheet entries, one row per entry.
create or replace function public.timesheet_export(
  p_from date, p_to date, p_status text default 'approved', p_project uuid default null,
  p_department text default null, p_employee uuid default null)
returns table (
  work_date date, emp_no text, employee_name text, department text, team text,
  project_code text, project_name text, task text, start_time time, end_time time,
  break_minutes integer, worked_minutes integer, status text, approved_by text, decided_at timestamptz)
language plpgsql volatile security definer set search_path = '' as $$
declare st text := lower(coalesce(p_status, 'approved'));
begin
  if auth.uid() is null or not public.is_member() or not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can export timesheet reports.';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then
    raise exception 'Choose a range of at most 13 months.';
  end if;
  if st not in ('approved', 'submitted', 'all') then raise exception 'Unknown status filter.'; end if;
  perform public._audit('Timesheet export', format('%s to %s (%s)', p_from, p_to, st));

  return query
  select t.work_date, coalesce(p.emp_no, ''), p.full_name,
         coalesce(nullif(btrim(p.department), ''), 'Unassigned'), coalesce(p.team, ''),
         pr.code, pr.name, t.task, t.start_time, t.end_time, t.break_min,
         (extract(epoch from (t.end_time - t.start_time)) / 60 - t.break_min)::int,
         t.status::text, rv.full_name, s.reviewed_at
    from public.time_entries t
    join public.profiles p on p.id = t.user_id
    join public.projects pr on pr.id = t.project_id
    left join public.daily_timesheets s on s.user_id = t.user_id and s.work_date = t.work_date
    left join public.profiles rv on rv.id = s.reviewed_by
   where t.work_date between p_from and p_to
     and (st = 'all' or t.status::text = st)
     and (p_project is null or t.project_id = p_project)
     and (p_employee is null or t.user_id = p_employee)
     and (p_department is null or coalesce(nullif(btrim(p.department), ''), 'Unassigned') = p_department)
   order by t.work_date, p.full_name, t.start_time;
end $$;
revoke all on function public.timesheet_export(date, date, text, uuid, text, uuid) from public, anon;
grant execute on function public.timesheet_export(date, date, text, uuid, text, uuid) to authenticated;

-- Approved leave, one row per leave DAY (the authoritative absence records). No reasons.
create or replace function public.leave_export(
  p_from date, p_to date, p_type text default null, p_department text default null, p_employee uuid default null)
returns table (
  work_date date, emp_no text, employee_name text, department text, team text,
  leave_type text, session text, leave_hours numeric, paid boolean,
  request_start date, request_end date, approved_by text, decided_at timestamptz)
language plpgsql volatile security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() or not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can export leave reports.';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then
    raise exception 'Choose a range of at most 13 months.';
  end if;
  perform public._audit('Leave export', format('%s to %s', p_from, p_to));

  return query
  select r.work_date, coalesce(p.emp_no, ''), p.full_name,
         coalesce(nullif(btrim(p.department), ''), 'Unassigned'), coalesce(p.team, ''),
         r.leave_type::text,
         case when r.leave_session = 'full' then 'Full day' when r.leave_session = 'AM' then 'Morning' else 'Afternoon' end,
         round(r.leave_minutes / 60.0, 2), r.leave_type <> 'unpaid',
         l.start_date, l.end_date, d.full_name, l.decided_at
    from public.leave_time_records r
    join public.profiles p on p.id = r.user_id
    join public.leave_requests l on l.id = r.leave_request_id
    left join public.profiles d on d.id = l.decided_by
   where r.status = 'active' and r.work_date between p_from and p_to
     and (p_type is null or r.leave_type::text = p_type)
     and (p_employee is null or r.user_id = p_employee)
     and (p_department is null or coalesce(nullif(btrim(p.department), ''), 'Unassigned') = p_department)
   order by r.work_date, p.full_name;
end $$;
revoke all on function public.leave_export(date, date, text, text, uuid) from public, anon;
grant execute on function public.leave_export(date, date, text, text, uuid) to authenticated;

-- Attendance from what the application actually records: the scheduled day, the approved worked
-- time, the leave of that day, and the first and last recorded times. Nothing is invented.
create or replace function public.attendance_export(
  p_from date, p_to date, p_department text default null, p_employee uuid default null)
returns table (
  work_date date, emp_no text, employee_name text, department text,
  scheduled_minutes integer, worked_minutes integer, leave_minutes integer,
  first_start time, last_end time, entries integer, timesheet_status text, note text)
language plpgsql volatile security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() or not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can export attendance reports.';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 120 then
    raise exception 'Choose a range of at most 4 months.';
  end if;
  perform public._audit('Attendance export', format('%s to %s', p_from, p_to));

  return query
  with people as (
    select p.id, coalesce(p.emp_no, '') as emp, p.full_name,
           coalesce(nullif(btrim(p.department), ''), 'Unassigned') as dept
      from public.profiles p
     where public._has_personal_workflow(p.id) and p.active
       and (p_employee is null or p.id = p_employee)
       and (p_department is null or coalesce(nullif(btrim(p.department), ''), 'Unassigned') = p_department)
  )
  select g::date, pe.emp, pe.full_name, pe.dept,
         public.employee_working_minutes(pe.id, g::date),
         coalesce((select sum(extract(epoch from (t.end_time - t.start_time)) / 60 - t.break_min)::int
                     from public.time_entries t
                    where t.user_id = pe.id and t.work_date = g::date and t.status = 'approved'), 0),
         public.employee_leave_minutes(pe.id, g::date),
         (select min(t.start_time) from public.time_entries t
           where t.user_id = pe.id and t.work_date = g::date and t.status = 'approved'),
         (select max(t.end_time) from public.time_entries t
           where t.user_id = pe.id and t.work_date = g::date and t.status = 'approved'),
         (select count(*)::int from public.time_entries t
           where t.user_id = pe.id and t.work_date = g::date and t.status = 'approved'),
         coalesce((select s.status::text from public.daily_timesheets s
                    where s.user_id = pe.id and s.work_date = g::date), 'none'),
         case when public.employee_working_minutes(pe.id, g::date) = 0 then 'Non-working day'
              when public.employee_leave_minutes(pe.id, g::date) >= public.employee_working_minutes(pe.id, g::date) then 'Approved leave'
              when public.employee_leave_minutes(pe.id, g::date) > 0 then 'Half-day leave'
              else '' end
    from people pe cross join generate_series(p_from, p_to, interval '1 day') g
   order by g::date, pe.full_name;
end $$;
revoke all on function public.attendance_export(date, date, text, uuid) from public, anon;
grant execute on function public.attendance_export(date, date, text, uuid) to authenticated;

-- Payroll-ready summary: the 0015 payroll export plus paid/unpaid leave split and planned effort.
-- The 0015 function is left exactly as it is, so existing downloads keep working.
create or replace function public.payroll_summary_export(p_from date, p_to date, p_department text default null)
returns table (
  emp_no text, employee_name text, department text, team text, job_position text,
  period_from date, period_to date, scheduled_hours numeric, worked_hours numeric,
  paid_leave_hours numeric, unpaid_leave_hours numeric, leave_days numeric,
  planned_hours numeric, days_not_submitted integer, hours_awaiting_approval numeric)
language plpgsql volatile security definer set search_path = '' as $$
declare last_closed date := least(p_to, public.org_today() - 1);
begin
  if auth.uid() is null or not public.is_member() or not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can export payroll data.';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then
    raise exception 'Choose a range of at most 13 months.';
  end if;
  perform public._audit('Payroll summary export', format('%s to %s', p_from, p_to));

  return query
  select coalesce(p.emp_no, ''), p.full_name,
         coalesce(nullif(btrim(p.department), ''), 'Unassigned'), coalesce(p.team, ''), coalesce(p.position, ''),
         p_from, p_to,
         round((select coalesce(sum(public.employee_working_minutes(p.id, g::date)), 0)
                  from generate_series(p_from, p_to, interval '1 day') g) / 60.0, 2),
         round((select coalesce(sum(extract(epoch from (t.end_time - t.start_time)) / 60 - t.break_min), 0)
                  from public.time_entries t
                 where t.user_id = p.id and t.work_date between p_from and p_to and t.status = 'approved') / 60.0, 2),
         round((select coalesce(sum(r.leave_minutes), 0) from public.leave_time_records r
                 where r.user_id = p.id and r.status = 'active' and r.work_date between p_from and p_to
                   and r.leave_type <> 'unpaid') / 60.0, 2),
         round((select coalesce(sum(r.leave_minutes), 0) from public.leave_time_records r
                 where r.user_id = p.id and r.status = 'active' and r.work_date between p_from and p_to
                   and r.leave_type = 'unpaid') / 60.0, 2),
         (select coalesce(sum(case when r.leave_session = 'full' then 1 else 0.5 end), 0)::numeric
            from public.leave_time_records r
           where r.user_id = p.id and r.status = 'active' and r.work_date between p_from and p_to),
         round((select coalesce(sum(public._allocated_minutes(p.id, g::date)), 0)
                  from generate_series(p_from, p_to, interval '1 day') g) / 60.0, 2),
         case when not p.tracks_time or last_closed < p_from then 0 else
           (select count(*)::int from generate_series(p_from, last_closed, interval '1 day') g
             where public.employee_working_minutes(p.id, g::date) > public.employee_leave_minutes(p.id, g::date)
               and not exists (select 1 from public.daily_timesheets s
                                where s.user_id = p.id and s.work_date = g::date
                                  and s.status in ('submitted', 'approved')))
         end,
         round((select coalesce(sum(extract(epoch from (t.end_time - t.start_time)) / 60 - t.break_min), 0)
                  from public.time_entries t
                 where t.user_id = p.id and t.work_date between p_from and p_to and t.status = 'submitted') / 60.0, 2)
    from public.profiles p
   where public._has_personal_workflow(p.id)
     and (p_department is null or coalesce(nullif(btrim(p.department), ''), 'Unassigned') = p_department)
     and (p.active
          or exists (select 1 from public.time_entries t where t.user_id = p.id and t.work_date between p_from and p_to)
          or exists (select 1 from public.leave_time_records r where r.user_id = p.id and r.status = 'active' and r.work_date between p_from and p_to))
   order by coalesce(nullif(btrim(p.department), ''), 'Unassigned'), p.full_name;
end $$;
revoke all on function public.payroll_summary_export(date, date, text) from public, anon;
grant execute on function public.payroll_summary_export(date, date, text) to authenticated;

-- The departments a report may be filtered by (HR and leadership only).
create or replace function public.report_departments()
returns table (department text, people integer)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() or not public.is_role('hr', 'chro', 'ceo') then
    raise exception 'Not allowed.';
  end if;
  return query
    select coalesce(nullif(btrim(p.department), ''), 'Unassigned'), count(*)::int
      from public.profiles p where p.active and public._has_personal_workflow(p.id)
     group by 1 order by 1;
end $$;
revoke all on function public.report_departments() from public, anon;
grant execute on function public.report_departments() to authenticated;

-- =====================================================================
-- 6. Indexes for the new queries
-- =====================================================================
create index if not exists time_entries_approved_date_idx on public.time_entries(work_date, user_id) where status = 'approved';
create index if not exists ltr_type_date_idx on public.leave_time_records(work_date, leave_type) where status = 'active';
create index if not exists leave_requests_pending_range_idx on public.leave_requests(start_date, end_date) where status = 'pending';

insert into public.audit_logs(actor_name, action, detail)
values ('Database operator', 'Update 0023 applied',
        'Capacity planning (project_allocations), utilisation overview and HR reporting exports added.');

commit;
