-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0015: capacity forecast, exports and reminders (Phase 1).
-- Runs on a database with every migration applied (0001 … 0015).
-- Uses its own accounts (prefix 0e…) and the real clock. Every day of the
-- week is made a working day for the duration of the test (restored at the end)
-- so results do not depend on which weekday the suite runs.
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
create or replace function test.h(p text) returns uuid language sql immutable as $$
  select ('0f000000-0000-0000-0000-0000000000' || p)::uuid
$$;
grant execute on function test.h(text) to authenticated;

create temp table u15_org as select allowed_email_domain, work_days from public.org_settings where id;
update public.org_settings set allowed_email_domain = null, work_days = '{1,2,3,4,5,6,7}' where id;
create temp table u15_hol as select * from public.holidays where holiday_date between public.org_today() - 1 and public.org_today() + 30;
delete from public.holidays where holiday_date between public.org_today() - 1 and public.org_today() + 30;

insert into auth.users(id, email, raw_user_meta_data) values
 (test.h('f1'), 'ceo@u15.test',   '{"full_name":"U15 CEO"}'),
 (test.h('c1'), 'chro@u15.test',  '{"full_name":"U15 CHRO"}'),
 (test.h('a1'), 'hr@u15.test',    '{"full_name":"U15 HR"}'),
 (test.h('b1'), 'mgr@u15.test',   '{"full_name":"U15 Manager"}'),
 (test.h('b2'), 'mgr2@u15.test',  '{"full_name":"U15 Manager Two"}'),
 (test.h('d1'), 'pm@u15.test',    '{"full_name":"U15 PM"}'),
 (test.h('d2'), 'pm2@u15.test',   '{"full_name":"U15 PM Two"}'),
 (test.h('e1'), 'emp1@u15.test',  '{"full_name":"U15 Employee One"}'),
 (test.h('e2'), 'emp2@u15.test',  '{"full_name":"U15 Employee Two"}'),
 (test.h('e3'), 'emp3@u15.test',  '{"full_name":"U15 Employee No Approver"}'),
 (test.h('9a'), 'admin@u15.test', '{"full_name":"U15 Admin"}');
select test.noerr('Setup: hierarchy for 0015',
  $$select public.operator_set_role(test.h('f1'), 'ceo', null),
           public.operator_set_role(test.h('c1'), 'chro', test.h('f1')),
           public.operator_set_role(test.h('a1'), 'hr', test.h('c1')),
           public.operator_set_role(test.h('b1'), 'manager', test.h('c1')),
           public.operator_set_role(test.h('b2'), 'manager', test.h('c1')),
           public.operator_set_role(test.h('d1'), 'pm', test.h('b1')),
           public.operator_set_role(test.h('d2'), 'pm', test.h('b1')),
           public.operator_set_role(test.h('e1'), 'employee', test.h('b1')),
           public.operator_set_role(test.h('e2'), 'employee', test.h('b1')),
           public.operator_set_role(test.h('e3'), 'employee', null),
           public.operator_set_role(test.h('9a'), 'admin', null)$$);
update public.profiles set tracks_time = true where id in (test.h('e1'), test.h('e2'), test.h('e3'), test.h('d1'));
update public.profiles set tracks_time = false where id = test.h('a1');
update public.profiles set department = 'U15 Eng' where id in (test.h('e1'), test.h('e2'), test.h('d1'));

insert into public.projects(code, name, pm_id, planned_hours) values ('U15A', 'U15 Alpha', test.h('d1'), 100), ('U15B', 'U15 Beta', test.h('d2'), 50);
insert into public.project_members(project_id, employee_id)
  select id, test.h('e1') from public.projects where code = 'U15A';
insert into public.project_members(project_id, employee_id)
  select id, test.h('e2') from public.projects where code = 'U15B';

-- e1 logs one hour today and submits; the Manager approves it.
select test.login(test.h('e1')); set role authenticated;
select test.noerr('Setup: e1 logs one hour on U15A today',
  $$insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min)
    values (auth.uid(), public.org_today(), (select id from public.projects where code = 'U15A'), 'Build', 'Feature work', '09:00', '10:00', 0)$$);
select test.noerr('Setup: e1 submits today', $$select public.submit_timesheet_day(public.org_today())$$);
-- e1: two days of annual leave in 10 days' time
insert into public.leave_requests(user_id, type, start_date, end_date, reason, status)
  values (auth.uid(), 'annual', public.org_today() + 10, public.org_today() + 11, 'Trip', 'pending');
reset role; select test.logout();

select test.login(test.h('b1')); set role authenticated;
select test.noerr('Setup: Manager approves e1''s timesheet',
  $$select public.decide_timesheet_day(test.h('e1'), public.org_today(), 'approved', null,
         (select revision from public.daily_timesheets where user_id = test.h('e1') and work_date = public.org_today()))$$);
select test.noerr('Setup: Manager approves e1''s leave',
  $$select public.decide_leave((select id from public.leave_requests where user_id = test.h('e1') and reason = 'Trip'), 'approved', null,
         (select revision from public.leave_requests where user_id = test.h('e1') and reason = 'Trip'))$$);
reset role; select test.logout();

-- e2: one pending day of leave on the same first day
select test.login(test.h('e2')); set role authenticated;
insert into public.leave_requests(user_id, type, start_date, end_date, reason, status)
  values (auth.uid(), 'casual', public.org_today() + 10, public.org_today() + 10, 'Errand', 'pending');
reset role; select test.logout();

-- ---------------------------------------------------------------------
-- 1. Capacity forecast
-- ---------------------------------------------------------------------
create temp table u15_cap (who text, user_id uuid, working int, leave int, pending int, available int);
grant all on u15_cap to authenticated;

select test.login(test.h('b1')); set role authenticated;
select test.noerr('CAP Manager: team forecast for the next 3 weeks',
  $$insert into u15_cap select 'b1', user_id, sum(working_minutes), sum(leave_minutes), sum(pending_minutes), sum(available_minutes)
    from public.capacity_forecast(public.org_today() + 8, public.org_today() + 14, 'team') group by user_id$$);
select test.err('CAP Manager: organisation scope is refused',
  $$select * from public.capacity_forecast(public.org_today(), public.org_today() + 7, 'org')$$, 'Not allowed');
select test.err('CAP Ranges longer than 13 weeks are refused',
  $$select * from public.capacity_forecast(public.org_today(), public.org_today() + 120, 'team')$$, 'at most 13 weeks');
reset role; select test.logout();

select test.ok('CAP Manager sees exactly the four people assigned to them',
  (select count(*) = 4 and bool_and(user_id in (test.h('d1'), test.h('d2'), test.h('e1'), test.h('e2'))) from u15_cap where who = 'b1'));
select test.ok('CAP Approved leave (2 days x 480 min) is taken off e1''s availability',
  (select working = 7 * 480 and leave = 960 and available = 5 * 480 and pending = 0 from u15_cap where who = 'b1' and user_id = test.h('e1')),
  (select format('%s', row(working, leave, pending, available)) from u15_cap where who = 'b1' and user_id = test.h('e1')));
select test.ok('CAP Pending leave is shown separately and not taken off availability',
  (select pending = 480 and available = 7 * 480 and leave = 0 from u15_cap where who = 'b1' and user_id = test.h('e2')));

select test.login(test.h('b2')); set role authenticated;
select test.ok('CAP A Manager with nobody assigned gets an empty forecast, not an error',
  (select count(*) = 0 from public.capacity_forecast(public.org_today(), public.org_today() + 7, 'team')));
reset role; select test.logout();

select test.login(test.h('e1')); set role authenticated;
select test.err('CAP Employee: team scope is refused', $$select * from public.capacity_forecast(public.org_today(), public.org_today() + 7, 'team')$$, 'Not allowed');
select test.err('CAP Employee: project scope is refused',
  $$select * from public.capacity_forecast(public.org_today(), public.org_today() + 7, 'project', (select id from public.projects where code = 'U15A'))$$, 'Not allowed');
reset role; select test.logout();

select test.login(test.h('d1')); set role authenticated;
select test.ok('CAP PM: own project forecast lists the team and the PM',
  (select count(distinct user_id) = 2 from public.capacity_forecast(public.org_today(), public.org_today() + 7, 'project', (select id from public.projects where code = 'U15A'))));
select test.err('CAP PM: another PM''s project is refused',
  $$select * from public.capacity_forecast(public.org_today(), public.org_today() + 7, 'project', (select id from public.projects where code = 'U15B'))$$, 'Not allowed');
reset role; select test.logout();

select test.login(test.h('a1')); set role authenticated;
select test.ok('CAP HR: organisation forecast includes the U15 workforce but never the CEO or admin',
  (select count(distinct user_id) filter (where user_id::text like '0f000000%') = 9
      and not bool_or(user_id in (test.h('f1'), test.h('9a')))
     from public.capacity_forecast(public.org_today(), public.org_today() + 7, 'org')));
reset role; select test.logout();

-- ---------------------------------------------------------------------
-- 2. Exports
-- ---------------------------------------------------------------------
select test.login(test.h('a1')); set role authenticated;
select test.ok('EXP HR payroll: e1 has 60 approved minutes and 2 annual days in range',
  (select approved_minutes = 60 and (leave_days->>'annual')::numeric = 2 and pending_minutes = 0
     from public.payroll_export(public.org_today(), public.org_today() + 14) where user_id = test.h('e1')));
select test.ok('EXP HR payroll: approver-less roles (CEO, admin) are not listed',
  not exists (select 1 from public.payroll_export(public.org_today(), public.org_today()) where user_id in (test.h('f1'), test.h('9a'))));
select test.err('EXP Payroll ranges over 3 months are refused',
  $$select * from public.payroll_export(public.org_today(), public.org_today() + 120)$$, 'at most 3 months');
select test.ok('EXP HR leave balances: five leave types for e1',
  (select count(*) = 5 from public.leave_balances_export(extract(year from public.org_today() + 10)::int) where user_id = test.h('e1')));
select test.ok('EXP HR project effort: sees every project',
  (select count(distinct code) >= 1 and bool_or(code = 'U15A') from public.project_effort_export(public.org_today() - 1, public.org_today())));
reset role; select test.logout();
select test.ok('EXP Payroll exports are audited with the actor',
  exists (select 1 from public.audit_logs where action = 'Payroll export' and actor_id = test.h('a1')));
select test.ok('EXP Leave balance exports are audited',
  exists (select 1 from public.audit_logs where action = 'Leave balances export' and actor_id = test.h('a1')));

select test.login(test.h('c1')); set role authenticated;
select test.noerr('EXP CHRO can export payroll', $$select * from public.payroll_export(public.org_today(), public.org_today())$$);
reset role; select test.logout();

select test.login(test.h('b1')); set role authenticated;
select test.err('SEC Manager cannot export payroll', $$select * from public.payroll_export(public.org_today(), public.org_today())$$, 'Only HR or the CHRO');
select test.err('SEC Manager cannot export leave balances', $$select * from public.leave_balances_export(2026)$$, 'Only HR or the CHRO');
select test.err('SEC Manager cannot export project effort', $$select * from public.project_effort_export(public.org_today(), public.org_today())$$, 'Not allowed');
reset role; select test.logout();
select test.login(test.h('f1')); set role authenticated;
select test.err('SEC CEO cannot export payroll', $$select * from public.payroll_export(public.org_today(), public.org_today())$$, 'Only HR or the CHRO');
select test.ok('EXP CEO sees project effort read-only',
  exists (select 1 from public.project_effort_export(public.org_today(), public.org_today()) where code = 'U15A'));
reset role; select test.logout();

select test.login(test.h('d1')); set role authenticated;
select test.ok('EXP PM sees effort on their own project (60 approved minutes from e1)',
  (select approved_minutes = 60 from public.project_effort_export(public.org_today(), public.org_today()) where code = 'U15A' and employee_id = test.h('e1')));
select test.ok('EXP PM does not see other PMs'' projects',
  not exists (select 1 from public.project_effort_export(public.org_today() - 400, public.org_today()) where code <> 'U15A' and code like 'U15%'));
reset role; select test.logout();
select test.login(test.h('e1')); set role authenticated;
select test.err('SEC Employee cannot export project effort', $$select * from public.project_effort_export(public.org_today(), public.org_today())$$, 'Not allowed');
reset role; select test.logout();

-- ---------------------------------------------------------------------
-- 3. Reminders
-- ---------------------------------------------------------------------
select test.ok('SEC reminders_due is not callable by signed-in users',
  not has_function_privilege('authenticated', 'public.reminders_due(date)', 'execute'));
select test.ok('SEC record_reminder is not callable by signed-in users',
  not has_function_privilege('authenticated', 'public.record_reminder(uuid,text,date,text,text,text,text,text)', 'execute'));
select test.ok('REM the service role can read the reminder settings',
  has_table_privilege('service_role', 'public.org_settings', 'select'));
select test.ok('SEC the service role can run reminders',
  has_function_privilege('service_role', 'public.reminders_due(date)', 'execute'));

select test.ok('REM e2 (tracks time, nothing submitted today) is due a timesheet reminder',
  exists (select 1 from public.reminders_due(public.org_today()) where user_id = test.h('e2') and kind = 'timesheet_missing'));
select test.ok('REM e1 (submitted today) is not reminded',
  not exists (select 1 from public.reminders_due(public.org_today()) where user_id = test.h('e1')));
select test.ok('REM the CEO and the System Administrator are never reminded about timesheets',
  not exists (select 1 from public.reminders_due(public.org_today()) where user_id in (test.h('f1'), test.h('9a'))));
select test.ok('REM people with time tracking off are not reminded',
  not exists (select 1 from public.reminders_due(public.org_today()) where user_id = test.h('a1') and kind = 'timesheet_missing'));
select test.ok('REM people without a valid approver are not reminded (they cannot submit)',
  not exists (select 1 from public.reminders_due(public.org_today()) where user_id = test.h('e3') and kind = 'timesheet_missing'));

-- age e2's pending leave so it counts as waiting too long
-- (the leave trigger protects these timestamps, so bypass triggers for this fixture only)
set session_replication_role = replica;
update public.leave_requests set last_submitted_at = now() - interval '30 hours', submitted_at = now() - interval '30 hours'
 where user_id = test.h('e2') and reason = 'Errand';
set session_replication_role = origin;
select test.ok('REM the Manager is due an approvals reminder for the request waiting over 24 h',
  exists (select 1 from public.reminders_due(public.org_today()) where user_id = test.h('b1') and kind = 'approvals_waiting' and item_count >= 1));
select test.ok('REM a Manager with nothing waiting gets no approvals reminder',
  not exists (select 1 from public.reminders_due(public.org_today()) where user_id = test.h('b2') and kind = 'approvals_waiting'));

select test.ok('REM recording the in-app reminder returns true the first time',
  public.record_reminder(test.h('e2'), 'timesheet_missing', public.org_today(), 'app', 'sent', null, 'Your timesheet for today has not been submitted yet.', '/timesheet'));
select test.ok('REM and false the second time (one reminder per person, kind and day)',
  not public.record_reminder(test.h('e2'), 'timesheet_missing', public.org_today(), 'app', 'sent', null, 'Your timesheet for today has not been submitted yet.', '/timesheet'));
select test.ok('REM exactly one in-app notification was created',
  (select count(*) = 1 from public.notifications where user_id = test.h('e2') and type = 'reminder'));
select test.ok('REM e2 is no longer due after the reminder was recorded',
  not exists (select 1 from public.reminders_due(public.org_today()) where user_id = test.h('e2') and kind = 'timesheet_missing'));

select test.login(test.h('e2')); set role authenticated;
select test.err('SEC a user cannot call reminders_due', $$select * from public.reminders_due(public.org_today())$$, 'permission denied');
select test.ok('SEC a user cannot read the reminder log', (select count(*) = 0 from public.reminder_log));
select test.err('SEC a user cannot write the reminder log',
  $$insert into public.reminder_log(user_id, kind, ref_date, channel, status) values (auth.uid(), 'timesheet_missing', public.org_today(), 'email', 'sent')$$, 'permission denied|row-level security');
select test.err('SEC a user cannot change reminder settings', $$select public.save_reminder_settings(true, 17, true, false, 24)$$, 'Only an active System Administrator');
reset role; select test.logout();

select test.login(test.h('9a')); set role authenticated;
select test.noerr('REM admin turns reminders on at 18:00', $$select public.save_reminder_settings(true, 18, true, true, 12)$$);
select test.err('REM hour outside 0–23 is refused', $$select public.save_reminder_settings(true, 24, true, true, 12)$$, 'between 0 and 23');
select test.err('REM waiting hours outside 1–168 is refused', $$select public.save_reminder_settings(true, 18, true, true, 0)$$, 'between 1 and 168');
select test.ok('REM admin can read the reminder log', (select count(*) >= 1 from public.reminder_log where user_id = test.h('e2')));
reset role; select test.logout();
select test.ok('REM settings saved', (select reminders_enabled and reminder_hour = 18 and reminder_slack and approval_reminder_hours = 12 from public.org_settings where id));
select test.ok('REM settings change is audited', exists (select 1 from public.audit_logs where action = 'Reminder settings changed' and actor_id = test.h('9a')));

-- restore org settings and holidays for any later suite
update public.org_settings o set allowed_email_domain = u.allowed_email_domain, work_days = u.work_days,
       reminders_enabled = false, reminder_hour = 17, reminder_slack = false, approval_reminder_hours = 24
  from u15_org u where o.id;
insert into public.holidays select * from u15_hol on conflict do nothing;

\o
\echo ===== UPDATE 0015 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more UPDATE 0015 tests failed.';
  end if;
end $$;
