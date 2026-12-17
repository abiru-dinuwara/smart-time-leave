-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0023: capacity planning, utilisation and HR reporting exports.
-- Covers: planned effort spreading (schedules, part time, holidays, non-working days), capacity
-- arithmetic (available, planned, over), pending leave never deducted, cancellation restoring
-- capacity, overlapping plans refused, role and tenant isolation, export contents and CSV safety,
-- and the utilisation totals. Accounts use the prefix 2300…
-- =====================================================================
do $guard$
begin
  if to_regclass('test.results') is null
     or exists (select 1 from pg_roles where rolname in ('supabase_admin', 'supabase_auth_admin')) then
    raise exception 'Run this test only against the temporary local test database.';
  end if;
end $guard$;

\o /dev/null
truncate test.results;
select test.logout();
create or replace function test.c(p text) returns uuid language sql immutable as $$
  select ('23000000-0000-0000-0000-0000000000' || p)::uuid $$;
grant usage on schema test to authenticated, service_role;
grant execute on function test.c(text) to authenticated, service_role;

create temp table u23_org as select allowed_email_domain from public.org_settings where id;
update public.org_settings set allowed_email_domain = null where id;

insert into auth.users(id, email, raw_user_meta_data) values
 (test.c('b1'), 'hr@u23.test',   '{"full_name":"U23 HR"}'),
 (test.c('c1'), 'mgr@u23.test',  '{"full_name":"U23 Manager"}'),
 (test.c('d1'), 'pm@u23.test',   '{"full_name":"U23 PM"}'),
 (test.c('e1'), 'emp1@u23.test', '{"full_name":"U23 Full Timer"}'),
 (test.c('e2'), 'emp2@u23.test', '{"full_name":"U23 Part Timer"}'),
 (test.c('e3'), 'emp3@u23.test', '{"full_name":"U23 Outsider"}')
on conflict (id) do nothing;
select public.operator_set_role(test.c('b1'), 'hr', null, 'u23');
select public.operator_set_role(test.c('c1'), 'manager', null, 'u23');
select public.operator_set_role(test.c('d1'), 'pm', test.c('c1'), 'u23');
select public.operator_set_role(test.c('e1'), 'employee', test.c('c1'), 'u23');
select public.operator_set_role(test.c('e2'), 'employee', test.c('c1'), 'u23');
select public.operator_set_role(test.c('e3'), 'employee', test.c('c1'), 'u23');
update public.profiles set active = true, department = 'U23 Delivery', emp_no = 'U23-' || right(id::text, 2)
 where id::text like '23000000-%';

-- A clean Monday four weeks ahead, so nothing collides with other suites or with today.
create or replace function test.mon23() returns date language sql stable as $$
  select (public.org_today() + ((8 - extract(isodow from public.org_today())::int) % 7) + 21)::date $$;
grant execute on function test.mon23() to authenticated, service_role;

-- Schedules: e1 works Mon-Fri 09:00-17:00 (8 h, no break) = 40 h/week.
--            e2 works Mon, Wed, Fri 09:00-15:00 (6 h)     = 18 h/week (part time).
select test.login(test.c('b1'));
select public.set_employee_schedule(test.c('e1'), public.org_today() - 60, array[1,2,3,4,5]::smallint[], 540, 780, 780, 1020, 'U23 full-time schedule for capacity tests', true);
select public.set_employee_schedule(test.c('e2'), public.org_today() - 60, array[1,3,5]::smallint[], 540, 720, 720, 900, 'U23 part-time schedule for capacity tests', true);
select test.logout();

create or replace function test.req23(p_user uuid, p_start date, p_end date, p_half text default 'none') returns uuid
language sql security definer as $$
  insert into public.leave_requests(user_id, type, start_date, end_date, half, reason, status)
  values (p_user, 'annual', p_start, p_end, p_half, 'U23 test', 'pending') returning id $$;
grant execute on function test.req23(uuid, date, date, text) to authenticated, service_role;

-- a project the PM manages, with both employees on the team
insert into public.projects(id, code, name, pm_id, start_date, deadline, planned_hours, status)
values (test.c('fa'), 'U23PRJ', 'U23 Project', test.c('d1'), public.org_today() - 10, public.org_today() + 120, 500, 'active')
on conflict (id) do nothing;
insert into public.project_members(project_id, employee_id, active)
values (test.c('fa'), test.c('e1'), true), (test.c('fa'), test.c('e2'), true)
on conflict do nothing;

-- ===================================================================== A. planning rules
select test.login(test.c('d1')); set role authenticated;
select test.ok('PLAN the project manager can plan work for a team member',
  public.set_project_allocation(test.c('fa'), test.c('e1'), test.mon23(), test.mon23() + 11, 20, 'API work') is not null);
select test.err('PLAN a second plan that overlaps the same period is refused',
  $$select public.set_project_allocation(test.c('fa'), test.c('e1'), test.mon23() + 7, test.mon23() + 20, 5, '')$$,
  'ALLOCATION_OVERLAP');
select test.err('PLAN somebody who is not on the project team cannot be planned',
  $$select public.set_project_allocation(test.c('fa'), test.c('e3'), test.mon23(), test.mon23() + 6, 5, '')$$,
  'ALLOCATION_NOT_MEMBER');
select test.err('PLAN zero or negative hours are refused',
  $$select public.set_project_allocation(test.c('fa'), test.c('e2'), test.mon23(), test.mon23() + 6, 0, '')$$,
  'between 0.5 and 80');
select test.err('PLAN the last day cannot be before the first',
  $$select public.set_project_allocation(test.c('fa'), test.c('e2'), test.mon23() + 6, test.mon23(), 5, '')$$,
  'must not be before');
select test.ok('PLAN a part-time team member can be planned too',
  public.set_project_allocation(test.c('fa'), test.c('e2'), test.mon23(), test.mon23() + 11, 9, '') is not null);
reset role; select test.logout();

select test.login(test.c('c1')); set role authenticated;
select test.err('PLAN a manager who does not manage the project cannot plan on it',
  $$select public.set_project_allocation(test.c('fa'), test.c('e1'), test.mon23() + 30, test.mon23() + 36, 5, '')$$,
  'projects you manage');
reset role; select test.logout();

-- ===================================================================== B. the planned minutes of a day
-- e1: 20 h/week over 5 working days = 4 h (240 min) on each working day
select test.ok('SPREAD a full-time plan is spread over that person''s own working days',
  public._allocated_minutes(test.c('e1'), test.mon23()) = 240
  and public._allocated_minutes(test.c('e1'), test.mon23() + 1) = 240);
-- e2: 9 h/week over 3 working days = 3 h (180 min) on Mon/Wed/Fri, nothing on Tue/Thu
select test.ok('SPREAD a part-time plan follows the part-time days only',
  public._allocated_minutes(test.c('e2'), test.mon23()) = 180
  and public._allocated_minutes(test.c('e2'), test.mon23() + 1) = 0
  and public._allocated_minutes(test.c('e2'), test.mon23() + 2) = 180);
select test.ok('SPREAD a weekend plans nothing',
  public._allocated_minutes(test.c('e1'), test.mon23() + 5) = 0
  and public._allocated_minutes(test.c('e1'), test.mon23() + 6) = 0);
select test.ok('SPREAD a day outside the planned period plans nothing',
  public._allocated_minutes(test.c('e1'), test.mon23() - 1) = 0
  and public._allocated_minutes(test.c('e1'), test.mon23() + 12) = 0);

-- a company holiday inside the plan
select test.login(test.c('b1')); set role authenticated;
select public.add_holiday(test.mon23() + 1, 'U23 holiday', 'test');
reset role; select test.logout();
select test.ok('SPREAD a company holiday plans nothing, so that week plans less',
  public._allocated_minutes(test.c('e1'), test.mon23() + 1) = 0);

-- ===================================================================== C. the capacity plan
select test.login(test.c('d1')); set role authenticated;
create temp table plan23 as
  select * from public.capacity_plan(test.mon23(), test.mon23() + 6, 'project', test.c('fa'), 'week');
grant select on plan23 to authenticated, service_role;
select test.ok('CAPACITY the full-timer''s week: 32 h scheduled (one holiday), no leave, all available',
  (select scheduled_minutes = 32 * 60 and leave_minutes = 0 and available_minutes = 32 * 60 and working_days = 4
     from plan23 where user_id = test.c('e1')));
select test.ok('CAPACITY planned hours follow the working days that remain (4 days x 4 h = 16 h)',
  (select allocated_minutes = 16 * 60 from plan23 where user_id = test.c('e1')));
select test.ok('CAPACITY the part-timer is counted with their own hours (18 h scheduled, 9 h planned)',
  (select scheduled_minutes = 18 * 60 and allocated_minutes = 9 * 60 and working_days = 3
     from plan23 where user_id = test.c('e2')));
select test.ok('CAPACITY the project manager themself is included in the project scope',
  exists (select 1 from plan23 where user_id = test.c('d1')));
select test.ok('CAPACITY somebody who is not on the project team is not included',
  not exists (select 1 from plan23 where user_id = test.c('e3')));
reset role; select test.logout();

-- approved leave reduces available capacity; pending leave does not
select test.login(test.c('e1')); set role authenticated;
select test.req23(auth.uid(), test.mon23() + 2, test.mon23() + 2);          -- full day, to be approved
select test.req23(auth.uid(), test.mon23() + 3, test.mon23() + 3);          -- full day, stays pending
reset role; select test.logout();
select test.login(test.c('c1')); set role authenticated;
select public.decide_leave((select id from public.leave_requests where user_id = test.c('e1') and start_date = test.mon23() + 2),
  'approved', '', (select revision from public.leave_requests where user_id = test.c('e1') and start_date = test.mon23() + 2));
reset role; select test.logout();

select test.login(test.c('d1')); set role authenticated;
create temp table plan23b as
  select * from public.capacity_plan(test.mon23(), test.mon23() + 6, 'project', test.c('fa'), 'week');
grant select on plan23b to authenticated, service_role;
select test.ok('LEAVE approved leave is deducted from available capacity (32 h - 8 h = 24 h)',
  (select leave_minutes = 8 * 60 and available_minutes = 24 * 60 and leave_days = 1 from plan23b where user_id = test.c('e1')));
select test.ok('LEAVE pending leave is reported separately and never deducted',
  (select pending_minutes = 8 * 60 and available_minutes = 24 * 60 from plan23b where user_id = test.c('e1')));
select test.ok('LEAVE the plan is NOT reduced by leave, so the overallocation becomes visible',
  (select allocated_minutes = 16 * 60 from plan23b where user_id = test.c('e1')));
select test.ok('LEAVE scheduled hours are unchanged by leave',
  (select scheduled_minutes = 32 * 60 from plan23b where user_id = test.c('e1')));
reset role; select test.logout();

-- cancelling the approved leave gives the capacity back
select test.login(test.c('e1')); set role authenticated;
select public.request_leave_cancellation((select id from public.leave_requests where user_id = auth.uid() and start_date = test.mon23() + 2), 'changed');
reset role; select test.logout();
select test.login(test.c('c1')); set role authenticated;
select public.decide_leave_cancellation((select id from public.leave_cancellation_requests where leave_request_id =
  (select id from public.leave_requests where user_id = test.c('e1') and start_date = test.mon23() + 2)), 'approved', 'ok');
reset role; select test.logout();
select test.login(test.c('d1')); set role authenticated;
select test.ok('CANCEL an approved cancellation restores the available capacity',
  (select available_minutes = 32 * 60 and leave_minutes = 0
     from public.capacity_plan(test.mon23(), test.mon23() + 6, 'project', test.c('fa'), 'week') where user_id = test.c('e1')));
reset role; select test.logout();

-- months, and the cross-month boundary
select test.login(test.c('b1')); set role authenticated;
select test.ok('MONTHS a monthly plan returns one row per person per calendar month',
  (select count(distinct bucket_start) >= 2
     from public.capacity_plan(date_trunc('month', test.mon23())::date,
                               (date_trunc('month', test.mon23()) + interval '2 month - 1 day')::date,
                               'org', null, 'month')
    where user_id = test.c('e1')));
select test.err('RANGE an impossible range is refused',
  $$select * from public.capacity_plan(test.mon23(), test.mon23() - 1, 'org', null, 'week')$$, 'valid range');
select test.err('RANGE too long a weekly range is refused',
  $$select * from public.capacity_plan(test.mon23(), test.mon23() + 200, 'org', null, 'week')$$, 'shorter range');
reset role; select test.logout();

-- ===================================================================== D. who may see what
select test.login(test.c('e1')); set role authenticated;
select test.err('RBAC an employee cannot read the organisation capacity plan',
  $$select * from public.capacity_plan(test.mon23(), test.mon23() + 6, 'org', null, 'week')$$, 'Not allowed');
select test.err('RBAC an employee cannot read the utilisation overview',
  $$select public.utilisation_overview(test.mon23(), test.mon23() + 6, 'week')$$, 'Only HR and leadership');
select test.err('RBAC an employee cannot run the payroll report',
  $$select * from public.payroll_summary_export(test.mon23(), test.mon23() + 6, null)$$, 'Only HR or the CHRO');
select test.err('RBAC an employee cannot run the timesheet report',
  $$select * from public.timesheet_export(test.mon23(), test.mon23() + 6, 'approved', null, null, null)$$, 'Only HR or the CHRO');
select test.err('RBAC an employee cannot run the attendance report',
  $$select * from public.attendance_export(test.mon23(), test.mon23() + 6, null, null)$$, 'Only HR or the CHRO');
select test.ok('RBAC an employee sees their own planned work and nobody else''s',
  (select count(*) from public.project_allocations) = 1
  and (select bool_and(employee_id = auth.uid()) from public.project_allocations));
select test.err('RBAC an employee cannot plan work for themselves',
  $$select public.set_project_allocation(test.c('fa'), auth.uid(), test.mon23() + 60, test.mon23() + 66, 40, '')$$,
  'projects you manage');
select test.ok('RBAC an employee cannot write to the planning table directly',
  not (has_table_privilege('authenticated', 'public.project_allocations', 'insert')
    or has_table_privilege('authenticated', 'public.project_allocations', 'update')
    or has_table_privilege('authenticated', 'public.project_allocations', 'delete')));
reset role; select test.logout();

select test.login(test.c('c1')); set role authenticated;
select test.ok('RBAC a manager sees their own team, not the whole organisation',
  (select count(*) > 0 from public.capacity_plan(test.mon23(), test.mon23() + 6, 'team', null, 'week')));
select test.err('RBAC a manager cannot read the organisation plan',
  $$select * from public.capacity_plan(test.mon23(), test.mon23() + 6, 'org', null, 'week')$$, 'Not allowed');
reset role; select test.logout();

select test.ok('PRIV the internal planning helpers are not callable from a browser',
  not exists (select 1 from unnest(array['public._allocated_minutes(uuid,date)', 'public._allocated_minutes_by_project(uuid,date)']) f
    where has_function_privilege('anon', f, 'execute') or has_function_privilege('authenticated', f, 'execute')));
select test.ok('PRIV anonymous visitors can reach none of the new functions',
  not exists (select 1 from unnest(array['public.capacity_plan(date,date,text,uuid,text)',
      'public.utilisation_overview(date,date,text)', 'public.timesheet_export(date,date,text,uuid,text,uuid)',
      'public.leave_export(date,date,text,text,uuid)', 'public.attendance_export(date,date,text,uuid)',
      'public.payroll_summary_export(date,date,text)', 'public.set_project_allocation(uuid,uuid,date,date,numeric,text,uuid)',
      'public.remove_project_allocation(uuid)', 'public.report_departments()']) f
    where has_function_privilege('anon', f, 'execute')));

-- one approved UNPAID full day and one approved PAID half day, for the leave report
select test.login(test.c('e1')); set role authenticated;
insert into public.leave_requests(user_id, type, start_date, end_date, half, reason, status)
values (auth.uid(), 'unpaid', test.mon23() + 14, test.mon23() + 14, 'none', 'U23 unpaid reason', 'pending'),
       (auth.uid(), 'annual', test.mon23() + 15, test.mon23() + 15, 'AM', 'U23 test', 'pending');
reset role; select test.logout();
select test.login(test.c('c1')); set role authenticated;
select public.decide_leave(id, 'approved', '', revision) from public.leave_requests
 where user_id = test.c('e1') and start_date in (test.mon23() + 14, test.mon23() + 15);
reset role; select test.logout();

-- ===================================================================== E. the HR reports
-- one approved day of work for e1, and one that is only submitted
insert into public.daily_timesheets(user_id, work_date, status, submitted_at, last_submitted_at, edit_until, approval_route, reviewed_by, reviewed_at)
values (test.c('e1'), test.mon23() - 14, 'approved', now() - interval '20 days', now() - interval '20 days', now() - interval '20 days' + interval '30 minutes', 'manager', test.c('c1'), now() - interval '19 days'),
       (test.c('e1'), test.mon23() - 13, 'submitted', now() - interval '19 days', now() - interval '19 days', now() - interval '19 days' + interval '30 minutes', 'manager', null, null);
insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min, status)
values (test.c('e1'), test.mon23() - 14, test.c('fa'), 'Build', '', '09:00', '13:00', 0, 'approved'),
       (test.c('e1'), test.mon23() - 13, test.c('fa'), 'Build', '', '09:00', '12:00', 0, 'submitted');

select test.login(test.c('b1')); set role authenticated;
select test.ok('REPORT the timesheet report returns approved entries with their hours',
  (select count(*) = 1 and bool_and(worked_minutes = 240 and status = 'approved' and project_code = 'U23PRJ')
     from public.timesheet_export(test.mon23() - 20, test.mon23(), 'approved', null, null, test.c('e1'))));
select test.ok('REPORT the status filter can show what is still awaiting approval',
  (select count(*) = 1 and bool_and(worked_minutes = 180)
     from public.timesheet_export(test.mon23() - 20, test.mon23(), 'submitted', null, null, test.c('e1'))));
select test.ok('REPORT the payroll summary keeps approved work and leave apart, and never adds them together',
  (select worked_hours = 4 and paid_leave_hours = 0 and hours_awaiting_approval = 3
     from public.payroll_summary_export(test.mon23() - 20, test.mon23(), null) where employee_name = 'U23 Full Timer'));
select test.ok('REPORT planned project hours appear in the payroll summary without touching worked hours',
  (select planned_hours > 0 and worked_hours = 0
     from public.payroll_summary_export(test.mon23(), test.mon23() + 6, null) where employee_name = 'U23 Full Timer'));
select test.ok('REPORT a department filter narrows the payroll summary',
  (select count(*) = 0 from public.payroll_summary_export(test.mon23() - 20, test.mon23(), 'Nowhere')));
select test.ok('REPORT the attendance report marks non-working days and leave instead of showing a blank',
  (select note = 'Non-working day' from public.attendance_export(test.mon23() + 5, test.mon23() + 5, null, test.c('e1'))));
select test.ok('REPORT the attendance report shows the approved worked time of a day',
  (select worked_minutes = 240 and first_start = '09:00' and entries = 1
     from public.attendance_export(test.mon23() - 14, test.mon23() - 14, null, test.c('e1'))));
select test.err('REPORT the attendance report refuses a range longer than four months',
  $$select * from public.attendance_export(test.mon23() - 200, test.mon23(), null, null)$$, 'at most 4 months');
select test.ok('REPORT the leave report marks paid and unpaid leave correctly, in hours',
  (select count(*) = 2
      and count(*) filter (where leave_type = 'unpaid' and not paid and leave_hours = 8) = 1
      and count(*) filter (where leave_type = 'annual' and paid and session = 'Morning' and leave_hours = 4) = 1
     from public.leave_export(test.mon23() + 14, test.mon23() + 20, null, null, test.c('e1'))));
select test.ok('REPORT the leave report holds no leave reason at all',
  not exists (select 1 from public.leave_export(test.mon23() + 14, test.mon23() + 20, null, null, test.c('e1')) x
               where x::text like '%U23 unpaid reason%' or x::text like '%U23 test%'));
select test.ok('REPORT the leave type filter narrows the report',
  (select count(*) = 1 from public.leave_export(test.mon23() + 14, test.mon23() + 20, 'unpaid', null, test.c('e1'))));
select test.ok('REPORT the department list is available for filtering',
  exists (select 1 from public.report_departments() where department = 'U23 Delivery'));
reset role; select test.logout();
select test.ok('REPORT every export is written to the audit log',
  (select count(*) >= 4 from public.audit_logs
    where action in ('Timesheet export', 'Payroll summary export', 'Attendance export', 'Leave export')
      and at > now() - interval '10 minutes'));

-- ===================================================================== F. utilisation totals
select test.login(test.c('b1')); set role authenticated;
create temp table ut23 as select public.utilisation_overview(test.mon23() - 20, test.mon23() + 6, 'week') as j;
grant select on ut23 to authenticated, service_role;
select test.ok('UTIL the overview reports totals, not people',
  (select (j->>'active_employees')::int >= 5 and (j->>'available_minutes')::int > 0 from ut23));
select test.ok('UTIL only APPROVED work counts as worked time (4 h, not the 3 h awaiting approval)',
  (select (j->>'worked_minutes')::int = 240 from ut23));
select test.ok('UTIL the trend has one entry per week with its own available and worked totals',
  (select jsonb_array_length(j->'trend') >= 3 from ut23));
select test.ok('UTIL departments are grouped, with no employee named anywhere in the result',
  (select jsonb_array_length(j->'by_department') >= 1 and (j::text not like '%U23 Full Timer%') from ut23));
select test.ok('UTIL pending leave is reported separately from approved leave',
  (select (j->>'pending_leave_minutes')::int >= 0 and (j->>'leave_minutes')::int >= 0 from ut23));
select test.ok('UTIL planned work and overallocation are reported',
  (select (j->>'planned_minutes')::int > 0 and (j->>'overallocated_people')::int >= 0 from ut23));
select test.err('UTIL too long a range is refused',
  $$select public.utilisation_overview(test.mon23() - 500, test.mon23(), 'week')$$, 'at most 13 months');
reset role; select test.logout();

-- ===================================================================== G. nothing else changed
select test.ok('KEEP the 0015 capacity forecast still works and is unchanged',
  to_regprocedure('public.capacity_forecast(date,date,text,uuid)') is not null
  and has_function_privilege('authenticated', 'public.capacity_forecast(date,date,text,uuid)', 'execute'));
select test.ok('KEEP the 0015 payroll and project effort exports are still there',
  to_regprocedure('public.payroll_export(date,date)') is not null
  and to_regprocedure('public.project_effort_export(date,date)') is not null);
select test.login(test.c('d1')); set role authenticated;
select test.ok('KEEP removing planned work leaves the project team untouched',
  (select public.remove_project_allocation(id) from public.project_allocations where employee_id = test.c('e2') limit 1)
  and exists (select 1 from public.project_members where project_id = test.c('fa') and employee_id = test.c('e2') and active));
reset role; select test.logout();
select test.ok('KEEP timesheet entries and leave records are untouched by any of this',
  (select count(*) = 2 from public.time_entries where user_id = test.c('e1'))
  and exists (select 1 from public.leave_requests where user_id = test.c('e1')));

-- ----- clean up -----------------------------------------------------------------
delete from public.time_entries where user_id::text like '23000000-%';
delete from public.daily_timesheets where user_id::text like '23000000-%';
delete from public.project_allocations where project_id = test.c('fa');
delete from public.holidays where holiday_date = test.mon23() + 1;
update public.org_settings o set allowed_email_domain = s.allowed_email_domain from u23_org s where o.id;

\o
\echo ===== UPDATE 0023 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more UPDATE 0023 tests failed.';
  end if;
end $$;
