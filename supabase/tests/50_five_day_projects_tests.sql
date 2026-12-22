-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- Run only through run_local_tests.sh against a throwaway local PostgreSQL.
-- Tests for migration 0006: five-day lock, exemptions, correction windows,
-- one timesheet per day for every role, project visibility.
-- =====================================================================
do $guard$
begin
  if exists (select 1 from pg_roles where rolname in ('supabase_admin', 'supabase_auth_admin'))
     or exists (select 1 from pg_namespace where nspname in ('storage', 'realtime', 'supabase_functions')) then
    raise exception 'STOP: this is a local test file and must not run on a Supabase project.';
  end if;
end $guard$;

\set ADMIN '00000000-0000-0000-0000-00000000000a'
\set HR1   '00000000-0000-0000-0000-0000000000a1'
\set HR2   '00000000-0000-0000-0000-0000000000a2'
\set LEAD  '00000000-0000-0000-0000-0000000000b1'
\set MGR   '00000000-0000-0000-0000-0000000000c1'
\set MGR2  '00000000-0000-0000-0000-0000000000c2'
\set PM    '00000000-0000-0000-0000-0000000000d1'
\set PM2   '00000000-0000-0000-0000-0000000000d2'
\set E1    '00000000-0000-0000-0000-0000000000e1'
\set E2    '00000000-0000-0000-0000-0000000000e2'
\set E3    '00000000-0000-0000-0000-0000000000e3'
\set WEB   '10000000-0000-0000-0000-000000000001'
\set APP   '10000000-0000-0000-0000-000000000002'
\set P_ACT  '30000000-0000-0000-0000-000000000001'
\set P_ARCH '30000000-0000-0000-0000-000000000002'
\set P_FUT  '30000000-0000-0000-0000-000000000003'
\set P_LATE '30000000-0000-0000-0000-000000000004'
\set P_OTH  '30000000-0000-0000-0000-000000000005'
\set P_GONE '30000000-0000-0000-0000-000000000006'

-- k days before today (company time zone)
create or replace function test.day(k int) returns date language sql stable as $$ select public.org_today() - k $$;
grant execute on function test.day(int) to authenticated;
\o /dev/null

-- --------------------------------------------------------------------- setup (as the database owner)
reset role; select test.logout();
-- people have been employed for a while (otherwise older days are "before_start")
update public.profiles set created_at = now() - interval '90 days';
-- everyone who tests timesheets is on WEB and APP
insert into public.project_members(project_id, employee_id)
select p, u from (values (:'WEB'::uuid), (:'APP'::uuid)) a(p),
                 (values (:'E1'::uuid), (:'E2'::uuid), (:'MGR2'::uuid), (:'PM2'::uuid), (:'HR2'::uuid), (:'LEAD'::uuid), (:'ADMIN'::uuid)) b(u)
where not exists (select 1 from public.project_members m where m.project_id = a.p and m.employee_id = b.u and m.active);
-- approvers for the roles that need one
update public.profiles set manager_id = :'LEAD' where id in (:'HR2', :'ADMIN');
delete from public.holidays where holiday_date >= public.org_today() - 40;

-- ===================================================================== DEADLINE CALCULATION
select test.ok('Deadline: 10 Dec -> frozen from 15 Dec 00:00 company time',
  public.timesheet_deadline('2026-12-10') = '2026-12-15 00:00:00+05:30'::timestamptz, public.timesheet_deadline('2026-12-10')::text);
select test.ok('Deadline: 11 Dec -> 16 Dec 00:00', public.timesheet_deadline('2026-12-11') = '2026-12-16 00:00:00+05:30'::timestamptz);
select test.ok('Deadline: 12 Dec -> 17 Dec 00:00', public.timesheet_deadline('2026-12-12') = '2026-12-17 00:00:00+05:30'::timestamptz);
select test.ok('Deadline: crosses the year end (29 Dec -> 3 Jan)', public.timesheet_deadline('2026-12-29') = '2027-01-03 00:00:00+05:30'::timestamptz);
update public.org_settings set timezone = 'America/New_York';
select test.ok('Deadline follows the configured time zone', public.timesheet_deadline('2026-12-10') = '2026-12-15 00:00:00-05:00'::timestamptz);
update public.org_settings set timezone = 'Not/AZone';
select test.ok('Invalid time zone falls back to UTC', public.timesheet_deadline('2026-12-10') = '2026-12-15 00:00:00+00'::timestamptz);
update public.org_settings set timezone = 'Asia/Colombo', ts_submit_window_days = 3;
select test.ok('Window is configurable (3 days: 10 Dec -> 13 Dec)', public.timesheet_deadline('2026-12-10') = '2026-12-13 00:00:00+05:30'::timestamptz);
update public.org_settings set ts_submit_window_days = 5;
select test.err('Window must be 1-31 days', $$update public.org_settings set ts_submit_window_days = 0$$, 'check constraint');
select test.ok('Default window is five calendar days (not working days)', (select ts_submit_window_days from public.org_settings) = 5);

-- ===================================================================== FIVE-DAY WINDOW (employee E1)
select test.login(:'E1'); set role authenticated;
select test.noerr('E1 adds entry for yesterday (inside window)',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values (auth.uid(),test.day(1),'10000000-0000-0000-0000-000000000001','Build','API','09:00','12:00',0)$$);
select test.noerr('E1 adds entry three days ago',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values (auth.uid(),test.day(3),'10000000-0000-0000-0000-000000000001','Build','API','09:00','12:00',0)$$);
select test.noerr('E1 adds entry on the final permitted day (today-4)',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values (auth.uid(),test.day(4),'10000000-0000-0000-0000-000000000001','Build','API','09:00','12:00',0)$$);
select test.err('E1 cannot add an entry after the window (today-5)',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values (auth.uid(),test.day(5),'10000000-0000-0000-0000-000000000001','Build','API','09:00','12:00',0)$$, 'frozen|row-level');
select test.err('E1 cannot add an entry for tomorrow',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values (auth.uid(),public.org_today()+1,'10000000-0000-0000-0000-000000000001','Build','API','09:00','12:00',0)$$, 'future|row-level');
select test.ok('timesheet_day_editable: today-4 open, today-5 frozen',
  public.timesheet_day_editable(auth.uid(), test.day(4)) and not public.timesheet_day_editable(auth.uid(), test.day(5)));
select test.ok('timesheet_day_editable is false for someone else''s timesheet',
  not public.timesheet_day_editable('00000000-0000-0000-0000-0000000000e2', test.day(1)));
select test.ok('One daily timesheet created per day (not per entry)',
  (select count(*) from public.daily_timesheets where user_id = auth.uid() and work_date in (test.day(1), test.day(3), test.day(4))) = 3);
select test.noerr('E1 submits the final permitted day', $$select public.submit_timesheet_day(test.day(4))$$);
select test.err('Duplicate submit RPC for that day is refused', $$select public.submit_timesheet_day(test.day(4))$$, 'already been submitted');
select test.noerr('E1 edits within 30 minutes of submitting',
  $$update public.time_entries set description='API v2' where user_id=auth.uid() and work_date=test.day(4)$$);
select test.err('E1 cannot submit a day that is frozen and never started', $$select public.submit_timesheet_day(test.day(5))$$, 'frozen');
select test.err('E1 cannot submit a future day', $$select public.submit_timesheet_day(public.org_today()+1)$$, 'future');
select test.err('E1 cannot reopen a frozen day by writing daily_timesheets',
  $$update public.daily_timesheets set correction_until = now() + interval '10 days' where user_id = auth.uid()$$, 'permission denied');
select test.err('E1 cannot call the internal lock function', $$select public._ts_lock_reason(auth.uid(), test.day(1))$$, 'permission denied');
reset role;

-- "Earliest deadline wins": 30-minute window still open, but the five-day deadline has passed.
select test.logout();
update public.org_settings set ts_submit_window_days = 4;   -- today-4 is now outside the window
select test.login(:'E1'); set role authenticated;
with u as (update public.time_entries set description='late' where user_id=auth.uid() and work_date=test.day(4) returning 1)
select test.ok('Five-day deadline beats an open 30-minute window (0 rows)', (select count(*) from u) = 0);
select test.ok('...with a "frozen" explanation', public.timesheet_day_editable(auth.uid(), test.day(4)) = false);
reset role; select test.logout();
update public.org_settings set ts_submit_window_days = 5;

-- Freeze happens automatically, with no job: a draft that was open becomes frozen at the deadline.
update public.org_settings set ts_submit_window_days = 3;  -- today-3 deadline is now in the past
select test.login(:'E1'); set role authenticated;
with u as (update public.time_entries set task='x' where user_id=auth.uid() and work_date=test.day(3) returning 1)
select test.ok('Open draft freezes at the deadline without any job (edit = 0 rows)', (select count(*) from u) = 0);
with d as (delete from public.time_entries where user_id=auth.uid() and work_date=test.day(3) returning 1)
select test.ok('Frozen entry cannot be deleted (0 rows)', (select count(*) from d) = 0);
select test.err('Frozen draft cannot be submitted', $$select public.submit_timesheet_day(test.day(3))$$, 'frozen');
select test.ok('Calendar shows the day as frozen',
  (select state from public.timesheet_calendar(test.day(3), test.day(3))) = 'frozen');
reset role; select test.logout();
update public.org_settings set ts_submit_window_days = 5;

-- 30-minute window over (still inside five days)
update public.daily_timesheets set edit_until = now() - interval '1 minute' where user_id = :'E1' and work_date = test.day(4);
select test.login(:'E1'); set role authenticated;
with u as (update public.time_entries set description='late' where user_id=auth.uid() and work_date=test.day(4) returning 1)
select test.ok('After 30 minutes normal editing is refused (0 rows)', (select count(*) from u) = 0);
reset role; select test.login(:'MGR'); set role authenticated;
select test.noerr('Manager approves E1''s day', $$select public.decide_timesheet_day('00000000-0000-0000-0000-0000000000e1', test.day(4), 'approved', '')$$);
reset role; select test.login(:'E1'); set role authenticated;
with u as (update public.time_entries set description='after approval' where user_id=auth.uid() and work_date=test.day(4) returning 1)
select test.ok('After approval editing is refused (0 rows)', (select count(*) from u) = 0);
with d as (delete from public.time_entries where user_id=auth.uid() and work_date=test.day(4) returning 1)
select test.ok('After approval deleting is refused (0 rows)', (select count(*) from d) = 0);
reset role;

-- Direct trigger path (RLS bypassed by the owner but with a user id): the trigger itself refuses.
select test.login(:'E1');
select test.err('Trigger refuses a frozen insert even if RLS were bypassed',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values ('00000000-0000-0000-0000-0000000000e1',test.day(6),'10000000-0000-0000-0000-000000000001','Build','API','09:00','10:00',0)$$, 'frozen');
select test.err('Trigger refuses another user''s entry',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values ('00000000-0000-0000-0000-0000000000e2',public.org_today(),'10000000-0000-0000-0000-000000000001','Build','API','09:00','10:00',0)$$, 'not allowed');
select test.logout();

-- Time tracking switched off: nothing can be logged (before 0006 an insert was possible)
update public.profiles set tracks_time = false where id = :'E3';
insert into public.project_members(project_id, employee_id) select :'WEB', :'E3'
 where not exists (select 1 from public.project_members where project_id = :'WEB' and employee_id = :'E3' and active);
select test.login(:'E3'); set role authenticated;
select test.err('User without time tracking cannot log time',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values (auth.uid(),public.org_today(),'10000000-0000-0000-0000-000000000001','Build','API','09:00','10:00',0)$$, 'row-level|not switched on');
reset role; select test.logout();
update public.profiles set tracks_time = true where id = :'E3';

-- ===================================================================== CALENDAR: LEAVE, HOLIDAYS, WEEKENDS, MISSING
-- Find concrete past dates (any date works; we pick by weekday so the test is stable every day)
create temp table d as
select
  (select g::date from generate_series(public.org_today()-30, public.org_today()-10, interval '1 day') g where extract(isodow from g) between 1 and 5 order by g limit 1) as w_missing,
  (select g::date from generate_series(public.org_today()-30, public.org_today()-10, interval '1 day') g where extract(isodow from g) between 1 and 5 order by g offset 1 limit 1) as w_leave,
  (select g::date from generate_series(public.org_today()-30, public.org_today()-10, interval '1 day') g where extract(isodow from g) between 1 and 5 order by g offset 2 limit 1) as w_half,
  (select g::date from generate_series(public.org_today()-30, public.org_today()-10, interval '1 day') g where extract(isodow from g) between 1 and 5 order by g offset 3 limit 1) as w_hol,
  (select g::date from generate_series(public.org_today()-30, public.org_today()-10, interval '1 day') g where extract(isodow from g) between 1 and 5 order by g offset 4 limit 1) as w_pending,
  (select g::date from generate_series(public.org_today()-30, public.org_today()-10, interval '1 day') g where extract(isodow from g) = 6 order by g limit 1) as sat,
  (select g::date from generate_series(public.org_today()-30, public.org_today()-10, interval '1 day') g where extract(isodow from g) = 7 order by g limit 1) as sun;
grant select on d to authenticated;

insert into public.holidays(holiday_date, name) select w_hol, 'Test holiday' from d;
-- approved leave written directly (past dates; the leave trigger would refuse a new past request)
set session_replication_role = replica;
insert into public.leave_requests(user_id, type, start_date, end_date, half, days, reason, status, approval_route)
select :'E1'::uuid, 'annual'::public.leave_type, w_leave, w_leave, 'none', 1, 'Test', 'approved'::public.leave_status, 'manager' from d
union all select :'E1'::uuid, 'annual'::public.leave_type, w_half, w_half, 'AM', 0.5, 'Test', 'approved', 'manager' from d
union all select :'E1'::uuid, 'casual'::public.leave_type, w_pending, w_pending, 'none', 1, 'Test', 'pending', 'manager' from d;
set session_replication_role = origin;

select test.login(:'E1'); set role authenticated;
select test.ok('Missing working day after the window = "missing" (not submitted, not fabricated)',
  (select state = 'missing' and required and entry_count = 0 from public.timesheet_calendar((select w_missing from d), (select w_missing from d))));
select test.ok('Approved full-day leave = "leave", not required',
  (select state = 'leave' and not required and on_leave from public.timesheet_calendar((select w_leave from d), (select w_leave from d))));
select test.ok('Approved half-day leave still required, for half the hours (4h)',
  (select required and leave_half = 'AM' and expected_minutes = 240 and state = 'missing' from public.timesheet_calendar((select w_half from d), (select w_half from d))));
select test.ok('Company holiday = "holiday", not required',
  (select state = 'holiday' and not required and holiday_name = 'Test holiday' from public.timesheet_calendar((select w_hol from d), (select w_hol from d))));
select test.ok('Pending leave is NOT treated as approved (still required)',
  (select state = 'missing' and required and not on_leave from public.timesheet_calendar((select w_pending from d), (select w_pending from d))));
select test.ok('Saturday and Sunday are not required (default Mon–Fri)',
  (select bool_and(state = 'non_working' and not required) from public.timesheet_calendar((select least(sat, sun) from d), (select greatest(sat, sun) from d)) c
   where extract(isodow from c.work_date) in (6, 7)));
select test.ok('Today is "not_started" or open, never "missing"',
  (select state in ('not_started', 'draft', 'submitted', 'approved', 'rejected', 'changes', 'non_working', 'holiday', 'leave')
   from public.timesheet_calendar(public.org_today(), public.org_today())));
select test.ok('Future days are "future"', (select state from public.timesheet_calendar(public.org_today()+1, public.org_today()+1)) = 'future');
select test.err('Calendar range is limited', $$select * from public.timesheet_calendar(public.org_today()-200, public.org_today())$$, 'up to 93 days');
select test.err('Employee cannot read a colleague''s calendar',
  $$select * from public.timesheet_calendar(public.org_today()-3, public.org_today(), '00000000-0000-0000-0000-0000000000e2')$$, 'not allowed');
reset role; select test.login(:'MGR'); set role authenticated;
select test.noerr('Line manager can read a direct report''s calendar',
  $$select * from public.timesheet_calendar(public.org_today()-3, public.org_today(), '00000000-0000-0000-0000-0000000000e1')$$);
reset role; select test.logout();
update public.org_settings set working_weekdays = '{1,2,3,4,5,6}';
select test.login(:'E1'); set role authenticated;
select test.ok('Configured 6-day week: Saturday becomes required',
  (select required and state = 'missing' from public.timesheet_calendar((select sat from d), (select sat from d))));
reset role; select test.logout();
update public.org_settings set working_weekdays = '{1,2,3,4,5}';
select test.ok('Leave day count still Mon–Fri by default', public.working_days('2026-12-07', '2026-12-13') = 5);
select test.err('Working week must be valid weekdays', $$update public.org_settings set working_weekdays = '{0,8}'$$, 'check constraint');

-- ===================================================================== CONTROLLED EXCEPTION 1: changes requested after the deadline
-- E1 submitted a day on time long ago; the manager only reviews it now (approval itself is never blocked).
insert into public.daily_timesheets(user_id, work_date, status, submitted_at, last_submitted_at, edit_until, approval_route)
values (:'E1', test.day(12), 'submitted', now() - interval '12 days', now() - interval '12 days', now() - interval '12 days' + interval '30 minutes', 'manager'),
       (:'E1', test.day(13), 'submitted', now() - interval '13 days', now() - interval '13 days', now() - interval '13 days' + interval '30 minutes', 'manager');
insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min, status)
values (:'E1', test.day(12), :'WEB', 'Build', 'Old work', '09:00', '12:00', 0, 'submitted'),
       (:'E1', test.day(13), :'WEB', 'Build', 'Old work', '09:00', '12:00', 0, 'submitted');

select test.login(:'MGR'); set role authenticated;
select test.noerr('Manager can still approve a day submitted on time, after its deadline',
  $$select public.decide_timesheet_day('00000000-0000-0000-0000-0000000000e1', test.day(13), 'approved', '')$$);
select test.noerr('Manager requests changes after the deadline (controlled exception)',
  $$select public.decide_timesheet_day('00000000-0000-0000-0000-0000000000e1', test.day(12), 'changes', 'Split the task')$$);
reset role;
select test.ok('...correction window recorded in history',
  exists (select 1 from public.timesheet_reviews where user_id = :'E1' and work_date = test.day(12) and action = 'Correction window granted'));
select test.ok('...and in the audit log', exists (select 1 from public.audit_logs where action = 'Timesheet correction window granted'));
select test.login(:'E1'); set role authenticated;
with u as (update public.time_entries set task='Build (split)' where user_id=auth.uid() and work_date=test.day(12) returning 1)
select test.ok('E1 can correct inside the granted window (1 row)', (select count(*) from u) = 1);
select test.noerr('E1 resubmits inside the granted window', $$select public.submit_timesheet_day(test.day(12))$$);
reset role; select test.logout();
-- window used up: send back again and let it expire
select test.login(:'MGR'); set role authenticated;
select test.noerr('Manager sends it back again', $$select public.decide_timesheet_day('00000000-0000-0000-0000-0000000000e1', test.day(12), 'changes', 'Again')$$);
reset role; select test.logout();
update public.daily_timesheets set correction_until = now() - interval '1 minute' where user_id = :'E1' and work_date = test.day(12);
select test.login(:'E1'); set role authenticated;
with u as (update public.time_entries set task='too late' where user_id=auth.uid() and work_date=test.day(12) returning 1)
select test.ok('Expired correction window: editing refused (0 rows)', (select count(*) from u) = 0);
select test.err('Expired correction window: resubmit refused', $$select public.submit_timesheet_day(test.day(12))$$, 'correction period');
select test.ok('Calendar shows the expired correction as frozen', (select state from public.timesheet_calendar(test.day(12), test.day(12))) = 'frozen');
reset role;

-- ===================================================================== CONTROLLED EXCEPTION 2: approver reopens a frozen day
select test.login(:'E1'); set role authenticated;
select test.err('Employee cannot reopen their own frozen day',
  $$select public.reopen_timesheet_day(auth.uid(), test.day(6), 'please')$$, 'own timesheet');
reset role; select test.login(:'E2'); set role authenticated;
select test.err('A colleague cannot reopen it',
  $$select public.reopen_timesheet_day('00000000-0000-0000-0000-0000000000e1', test.day(6), 'please')$$, 'approver');
reset role; select test.login(:'HR1'); set role authenticated;
select test.err('HR cannot reopen an employee-route day (line manager decides)',
  $$select public.reopen_timesheet_day('00000000-0000-0000-0000-0000000000e1', test.day(6), 'please')$$, 'approver');
reset role; select test.login(:'MGR'); set role authenticated;
select test.err('Reason is mandatory', $$select public.reopen_timesheet_day('00000000-0000-0000-0000-0000000000e1', test.day(6), '  ')$$, 'reason');
select test.err('A day that is not frozen cannot be reopened',
  $$select public.reopen_timesheet_day('00000000-0000-0000-0000-0000000000e1', test.day(1), 'x')$$, 'not frozen');
select test.err('An approved day cannot be reopened',
  $$select public.reopen_timesheet_day('00000000-0000-0000-0000-0000000000e1', test.day(13), 'x')$$, 'can be reopened');
select test.noerr('Line manager reopens a missing (never started) frozen day',
  $$select public.reopen_timesheet_day('00000000-0000-0000-0000-0000000000e1', test.day(6), 'Was on a client site')$$);
reset role;
select test.ok('...reopening is recorded in history with the reason',
  exists (select 1 from public.timesheet_reviews where user_id = :'E1' and work_date = test.day(6) and action = 'Reopened for correction' and note like 'Was on a client site%'));
select test.ok('...and the employee is notified', exists (select 1 from public.notifications where user_id = :'E1' and text like '%reopened your timesheet%'));
select test.login(:'E1'); set role authenticated;
select test.noerr('E1 can now log the reopened day',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values (auth.uid(),test.day(6),'10000000-0000-0000-0000-000000000001','Client','On site','09:00','17:00',60)$$);
select test.noerr('E1 submits the reopened day', $$select public.submit_timesheet_day(test.day(6))$$);
reset role;


-- ===================================================================== APPROVER VIEW OF FROZEN DAYS
select test.login(:'MGR'); set role authenticated;
select test.ok('Line manager sees a report''s missing day in team_frozen_days',
  exists (select 1 from public.team_frozen_days(30) where user_id = '00000000-0000-0000-0000-0000000000e1' and work_date = (select w_missing from d)));
select test.ok('...but not the leave day or holiday', not exists (select 1 from public.team_frozen_days(30)
  where user_id = '00000000-0000-0000-0000-0000000000e1' and work_date in ((select w_leave from d), (select w_hol from d))));
select test.ok('...and never their own days', not exists (select 1 from public.team_frozen_days(30) where user_id = auth.uid()));
select test.ok('...and not people they do not approve', not exists (select 1 from public.team_frozen_days(30) where user_id = '00000000-0000-0000-0000-0000000000a2'));
reset role; select test.login(:'E2'); set role authenticated;
select test.ok('Employee without reports sees nobody in team_frozen_days', not exists (select 1 from public.team_frozen_days(30)));
reset role; select test.login(:'HR1'); set role authenticated;
select test.ok('HR does not see employee-route days (line manager decides those)',
  not exists (select 1 from public.team_frozen_days(30) where user_id = '00000000-0000-0000-0000-0000000000e1'));
reset role;

-- ===================================================================== ONE TIMESHEET PER DAY — EVERY ROLE
-- Each role logs two entries on two projects for yesterday, submits once, a second submit is refused.
create or replace function test.one_per_day(p_label text) returns void language plpgsql as $$
begin
  perform test.noerr(p_label || ': entry on WEB',
    $q$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
       values (auth.uid(),test.day(1),'10000000-0000-0000-0000-000000000001','Dev','Feature','09:00','12:00',0)$q$);
  perform test.noerr(p_label || ': entry on APP (same day)',
    $q$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
       values (auth.uid(),test.day(1),'10000000-0000-0000-0000-000000000002','Test','Checks','13:00','15:00',0)$q$);
  perform test.ok(p_label || ': both entries in ONE daily timesheet',
    (select count(*) from public.daily_timesheets where user_id = auth.uid() and work_date = test.day(1)) = 1
    and (select count(*) from public.time_entries where user_id = auth.uid() and work_date = test.day(1)) = 2);
  perform test.noerr(p_label || ': submits once', $q$select public.submit_timesheet_day(test.day(1))$q$);
  perform test.err(p_label || ': second submission refused', $q$select public.submit_timesheet_day(test.day(1))$q$, 'already been submitted');
end $$;
grant execute on function test.one_per_day(text) to authenticated;

select test.login(:'E2');    set role authenticated; select test.one_per_day('Employee');         reset role;
select test.login(:'MGR2');  set role authenticated; select test.one_per_day('Manager');          reset role;
select test.login(:'PM2');   set role authenticated; select test.one_per_day('Project Manager');  reset role;
select test.login(:'HR2');   set role authenticated; select test.one_per_day('HR');               reset role;
select test.login(:'LEAD');  set role authenticated; select test.one_per_day('Leadership');       reset role;
select test.login(:'ADMIN'); set role authenticated; select test.one_per_day('Admin (tracks time)'); reset role;

select test.logout();
select test.err('Database uniqueness: a second daily timesheet row is refused',
  $$insert into public.daily_timesheets(user_id, work_date) values ('00000000-0000-0000-0000-0000000000e2', test.day(1))$$, 'duplicate key|one_per_day');
select test.ok('daily_timesheets_one_per_day constraint is still in place',
  exists (select 1 from pg_constraint where conname = 'daily_timesheets_one_per_day' and contype = 'u'));
select test.login(:'E2'); set role authenticated;
select test.noerr('Several entries in one statement still make one timesheet',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min) values
    (auth.uid(),test.day(2),'10000000-0000-0000-0000-000000000001','A','a','09:00','10:00',0),
    (auth.uid(),test.day(2),'10000000-0000-0000-0000-000000000002','B','b','10:00','11:00',0),
    (auth.uid(),test.day(2),'10000000-0000-0000-0000-000000000001','C','c','11:00','12:00',0)$$);
select test.ok('...one timesheet, three entries',
  (select count(*) from public.daily_timesheets where user_id = auth.uid() and work_date = test.day(2)) = 1
  and (select count(*) from public.time_entries where user_id = auth.uid() and work_date = test.day(2)) = 3);
select test.err('Employee cannot insert a daily timesheet row directly',
  $$insert into public.daily_timesheets(user_id, work_date) values (auth.uid(), test.day(3))$$, 'permission denied');
reset role;

-- ===================================================================== PROJECT VISIBILITY
select test.logout();
insert into public.projects(id, code, name, description, pm_id, start_date, deadline, status, planned_hours) values
 (:'P_ACT',  'ACT',  'Active project',   'Running now',    :'PM', public.org_today() - 30, public.org_today() + 30, 'active',   100),
 (:'P_ARCH', 'ARCH', 'Archived project', 'Done',           :'PM', public.org_today() - 90, public.org_today() - 10, 'archived', 0),
 (:'P_FUT',  'FUT',  'Future project',   'Starts later',   :'PM', public.org_today() + 10, public.org_today() + 60, 'active',   0),
 (:'P_LATE', 'LATE', 'Overdue project',  'Past deadline',  :'PM', public.org_today() - 60, public.org_today() - 1,  'active',   0),
 (:'P_OTH',  'OTH',  'Other project',    'Not E1''s',      :'PM2', null, null, 'active', 0),
 (:'P_GONE', 'GONE', 'Left project',     'E1 was removed', :'PM', null, null, 'active', 0);
insert into public.project_members(project_id, employee_id) values
 (:'P_ACT', :'E1'), (:'P_ACT', :'E2'), (:'P_ARCH', :'E1'), (:'P_FUT', :'E1'), (:'P_LATE', :'E1'), (:'P_OTH', :'E2'), (:'P_GONE', :'E1');

select test.login(:'PM'); set role authenticated;
select test.noerr('PM unassigns E1 from GONE', $$select public.unassign_project_member('30000000-0000-0000-0000-000000000006', '00000000-0000-0000-0000-0000000000e1')$$);
reset role;

select test.login(:'E1'); set role authenticated;
select test.ok('My Active Projects: assigned active project shown', exists (select 1 from public.my_active_projects() where code = 'ACT'));
select test.ok('My Active Projects: archived project not shown', not exists (select 1 from public.my_active_projects() where code = 'ARCH'));
select test.ok('My Active Projects: unassigned project not shown', not exists (select 1 from public.my_active_projects() where code = 'OTH'));
select test.ok('My Active Projects: removed from project -> not shown', not exists (select 1 from public.my_active_projects() where code = 'GONE'));
select test.ok('My Active Projects: future start not shown as running', not exists (select 1 from public.my_active_projects() where code = 'FUT'));
select test.ok('My Active Projects: overdue but active is shown, flagged overdue', (select overdue from public.my_active_projects() where code = 'LATE'));
select test.ok('Team: PM name and teammate names are included',
  (select pm_name = 'Pia PM' and team_count = 2 and team @> '[{"name":"Ed Employee"}]'::jsonb from public.my_active_projects() where code = 'ACT'));
select test.ok('Team: no e-mail or other private fields',
  (select bool_and(not (p ? 'email') and not (p ? 'emp_no') and not (p ? 'id')) from public.my_active_projects() m, jsonb_array_elements(m.team) p));
select test.ok('Employee cannot read an unrelated project by id (0 rows)',
  not exists (select 1 from public.projects where id = '30000000-0000-0000-0000-000000000005'));
select test.ok('Employee cannot list all projects', not exists (select 1 from public.projects where code = 'OTH'));
select test.ok('Employee still reads projects from their own history (e.g. a project they left)',
  exists (select 1 from public.projects where code = 'GONE'));
select test.ok('Employee sees only their own membership rows', not exists (select 1 from public.project_members where employee_id <> auth.uid()));
select test.ok('project_hours hides unrelated projects', not exists (select 1 from public.project_hours() where project_id = '30000000-0000-0000-0000-000000000005'));
select test.err('Employee cannot assign themselves to a project',
  $$select public.assign_project_member('30000000-0000-0000-0000-000000000005', auth.uid())$$, 'only change the team');
with u as (update public.projects set name = 'x' where code = 'ACT' returning 1)
select test.ok('Employee cannot change a project (0 rows)', (select count(*) from u) = 0);
reset role;
select test.ok('...and the project was not changed', (select name from public.projects where code = 'ACT') = 'Active project');

select test.login(:'PM2'); set role authenticated;
select test.ok('PM reads own project', exists (select 1 from public.projects where code = 'OTH'));
select test.ok('PM cannot read another PM''s project they are not on', not exists (select 1 from public.projects where code = 'ACT'));
reset role; select test.login(:'HR1'); set role authenticated;
select test.ok('HR reads all projects', (select count(*) from public.projects where code in ('ACT','ARCH','FUT','LATE','OTH','GONE')) = 6);
reset role; select test.login(:'LEAD'); set role authenticated;
select test.ok('Leadership reads all projects', (select count(*) from public.projects where code in ('ACT','ARCH','FUT','LATE','OTH','GONE')) = 6);
reset role; select test.login(:'MGR'); set role authenticated;
select test.ok('Line manager reads projects their reports logged time on (for approvals)', exists (select 1 from public.projects where code = 'WEB'));
select test.ok('Line manager cannot read unrelated projects', not exists (select 1 from public.projects where code = 'FUT'));
reset role; select test.login(:'PM'); set role authenticated;
select test.noerr('PM can still assign people to own project', $$select public.assign_project_member('30000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000e3')$$);
reset role; select test.login(:'E3'); set role authenticated;
select test.ok('Newly assigned employee sees the project on the dashboard', exists (select 1 from public.my_active_projects() where code = 'ACT'));
reset role; select test.login(:'ADMIN'); set role authenticated;
select test.ok('Admin reads all projects', (select count(*) from public.projects where code in ('ACT','ARCH','FUT','LATE','OTH','GONE')) = 6);
reset role;

-- anon has no access to the new functions
select test.ok('anon cannot call my_active_projects', not has_function_privilege('anon', 'public.my_active_projects()', 'execute'));
select test.ok('anon cannot call timesheet_calendar', not has_function_privilege('anon', 'public.timesheet_calendar(date,date,uuid)', 'execute'));
select test.ok('anon cannot call team_frozen_days', not has_function_privilege('anon', 'public.team_frozen_days(int)', 'execute'));
select test.ok('anon cannot call reopen_timesheet_day', not has_function_privilege('anon', 'public.reopen_timesheet_day(uuid,date,text)', 'execute'));
select test.ok('authenticated cannot call _ts_lock_reason', not has_function_privilege('authenticated', 'public._ts_lock_reason(uuid,date)', 'execute'));
\o
