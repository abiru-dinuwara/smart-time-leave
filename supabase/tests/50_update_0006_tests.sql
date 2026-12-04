-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- Run only through run_local_tests.sh against a throwaway local PostgreSQL.
-- It creates fake users, changes roles and deletes data.
-- To check your real Supabase database, use verify_0006_supabase.sql instead.
-- =====================================================================
do $guard$
begin
  if exists (select 1 from pg_roles where rolname in ('supabase_admin', 'supabase_auth_admin'))
     or exists (select 1 from pg_namespace where nspname in ('storage', 'realtime', 'supabase_functions')) then
    raise exception 'STOP: this is a local test file and must not run on a Supabase project. Use supabase/tests/verify_0006_supabase.sql instead.';
  end if;
end $guard$;

-- UPDATE 0006 feature + security tests. Runs AFTER 0006 has been applied to a
-- database that already contains the 0005 regression data (proving the upgrade
-- preserved it). All new scenarios use an isolated set of @u06.test users so
-- they never collide with the legacy seed, whatever today's date is.

-- Isolated, date-safe world --------------------------------------------------
\set M6 '06000000-0000-0000-0000-0000000000c1'
\set H6 '06000000-0000-0000-0000-0000000000a1'
\set A6 '06000000-0000-0000-0000-00000000000a'
\set E6 '06000000-0000-0000-0000-0000000000e1'
\set F6 '06000000-0000-0000-0000-0000000000e2'
\set G6 '06000000-0000-0000-0000-0000000000e3'
\set N6 '06000000-0000-0000-0000-0000000000e9'
\set PR6 '06000000-0000-0000-0000-0000000000f1'

reset role;
insert into auth.users(id, email, raw_user_meta_data) values
 (:'M6','m6@u06.test','{"full_name":"Mia Manager06"}'),
 (:'H6','h6@u06.test','{"full_name":"Hal HR06"}'),
 (:'A6','a6@u06.test','{"full_name":"Al Admin06"}'),
 (:'E6','e6@u06.test','{"full_name":"Ela Emp06"}'),
 (:'F6','f6@u06.test','{"full_name":"Fin Emp06"}'),
 (:'G6','g6@u06.test','{"full_name":"Gus Emp06"}'),
 (:'N6','n6@u06.test','{"full_name":"Nia NoMgr06"}');
update public.profiles set role='manager' where id=:'M6';
update public.profiles set role='hr'      where id=:'H6';
update public.profiles set role='admin'   where id=:'A6';
update public.profiles set manager_id=:'M6', department='Lab06' where id in (:'E6', :'F6', :'G6');

insert into public.projects(id, code, name, planned_hours) values (:'PR6','PRJ06','Project 06', 100);
insert into public.project_members(project_id, employee_id, assigned_at)
values (:'PR6', :'E6', now()), (:'PR6', :'F6', now()), (:'PR6', :'G6', now());

-- helper: k-th most recent weekday strictly before today (ignores holidays — the
-- seed adds none near these dates), used for backdating / historical tests.
create or replace function test.prev_wd(k int) returns date language sql stable as $$
  select g::date from generate_series(public.org_today() - 25, public.org_today() - 1, interval '1 day') g
  where extract(isodow from g) < 6
  order by g desc offset (k - 1) limit 1
$$;
grant execute on function test.prev_wd(int) to authenticated;

\o /dev/null
truncate test.results;

-- ===================================================================== UPGRADE PRESERVATION
select test.ok('0006: existing 0005 users preserved',
  (select count(*) from public.profiles where email like '%@co.test') = 12);
select test.ok('0006: existing approval history preserved',
  (select count(*) from public.leave_history) > 0 and (select count(*) from public.timesheet_reviews) > 0);
select test.ok('0006: project_members back-fill preserved',
  (select count(*) from public.project_members) > 0);
select test.ok('0006: approved legacy leave back-filled to leave_time_records (flagged historical)',
  exists (select 1 from public.leave_time_records r join public.leave_requests l on l.id = r.leave_request_id
          where l.user_id = '00000000-0000-0000-0000-0000000000e1' and r.status = 'active' and r.historical_estimate));

-- ===================================================================== SCHEDULE ENGINE
select test.ok('Upgrade preserves a legacy 16h 15m day within midnight',
  (select day_end_min = 1440 and public.employee_working_minutes(:'E6', test.nmon(1)) = 975
   from public.org_settings where id));

update public.org_settings set hours_per_day = 8, day_start_min = 540, break_start_min = 780,
  break_end_min = 840, day_end_min = 1080 where id;

select test.ok('Default schedule = Mon–Fri, 8h (480 scheduled minutes)',
  (select public.employee_working_minutes(:'E6', test.nmon(1))) = 480
  and (select public.employee_working_minutes(:'E6', test.nmon(1) + 5)) = 0);  -- Saturday
select test.ok('Non-working day (weekend) has zero scheduled minutes and is not a work day',
  not public.is_work_day(:'E6', test.nmon(1) + 6) and public.employee_working_minutes(:'E6', test.nmon(1) + 6) = 0);
select test.ok('Default half sessions are 240 / 240 minutes',
  (select public.employee_session_minutes(public.get_employee_work_schedule(:'E6', test.nmon(1)), 'AM')) = 240
  and (select public.employee_session_minutes(public.get_employee_work_schedule(:'E6', test.nmon(1)), 'PM')) = 240);

-- public holiday removes scheduled minutes
insert into public.holidays(holiday_date, name) values (test.nmon(2), 'Test Holiday 06');
select test.ok('Public holiday makes a weekday non-working (0 scheduled minutes)',
  not public.is_work_day(:'E6', test.nmon(2)) and public.employee_working_minutes(:'E6', test.nmon(2)) = 0);

-- employee override: a 6-hour, unequal-session day from an effective date
reset role; select test.login(:'H6'); set role authenticated;
select test.noerr('HR sets an employee schedule override',
  $$select public.set_employee_schedule('06000000-0000-0000-0000-0000000000e2', public.org_today(),
      array[1,2,3,4,5]::smallint[], 540, 720, 750, 990, 'Short day')$$);  -- 09:00-12:00 (180) + 12:30-16:30 (240) = 420
reset role;
select test.ok('Employee schedule override applies on/after its effective date',
  public.employee_working_minutes(:'F6', public.org_today()) = 420
  and (select public.employee_session_minutes(public.get_employee_work_schedule(:'F6', public.org_today()), 'AM')) = 180
  and (select public.employee_session_minutes(public.get_employee_work_schedule(:'F6', public.org_today()), 'PM')) = 240);
reset role; select test.login(:'E6'); set role authenticated;
select test.err('Only HR/admin may set a schedule override (employee refused)',
  $$select public.set_employee_schedule(auth.uid(), public.org_today(), array[1,2,3,4,5]::smallint[], 540, 780, 840, 1080, '')$$,
  'HR or an administrator');
reset role; select test.login(:'M6'); set role authenticated;
select test.err('A manager cannot set a schedule override either',
  $$select public.set_employee_schedule('06000000-0000-0000-0000-0000000000e1', public.org_today(), array[1,2,3,4,5]::smallint[], 540, 780, 840, 1080, '')$$,
  'HR or an administrator');
reset role;

-- ===================================================================== BACKDATING
reset role; update public.org_settings set timesheet_backdate_days = 0 where id;
select test.login(:'E6'); set role authenticated;
select test.err('Backdating disabled by default: past date refused',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values (auth.uid(), test.prev_wd(1), '06000000-0000-0000-0000-0000000000f1','Work','x','09:00','10:00',0)$$,
  'only be logged for today|backdat|row-level');
select test.err('Future date always refused',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values (auth.uid(), public.org_today()+1, '06000000-0000-0000-0000-0000000000f1','Work','x','09:00','10:00',0)$$,
  'only be logged for today|backdat|row-level');
reset role; update public.org_settings set timesheet_backdate_days = 5 where id;
select test.login(:'E6'); set role authenticated;
select test.noerr('Backdating within window: a recent working day is allowed',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values (auth.uid(), test.prev_wd(1), '06000000-0000-0000-0000-0000000000f1','Work','Backfill','09:00','12:00',0)$$);
select test.err('Backdating outside window: too-old working day refused',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values (auth.uid(), test.prev_wd(6), '06000000-0000-0000-0000-0000000000f1','Work','x','09:00','10:00',0)$$,
  'only be logged for today|backdat|row-level');
select test.noerr('Backdated day can be submitted', $$select public.submit_timesheet_day(test.prev_wd(1))$$);
reset role; update public.org_settings set timesheet_backdate_days = 0 where id;

-- ===================================================================== LEAVE SYNCHRONISATION
reset role; select test.login(:'E6'); set role authenticated;
select test.noerr('E6 submits full-day leave (pending)',
  $$insert into public.leave_requests(user_id,type,start_date,end_date,reason,status)
    values (auth.uid(),'annual',test.nmon(3),test.nmon(3)+1,'Holiday','pending')$$);
select test.ok('Pending leave generates NO official leave-time records',
  (select count(*) from public.leave_time_records r join public.leave_requests l on l.id=r.leave_request_id
   where l.user_id=auth.uid() and l.start_date=test.nmon(3) and r.status='active') = 0);
reset role; select test.login(:'M6'); set role authenticated;
select test.noerr('Manager approves E6 full-day leave',
  $$select public.decide_leave((select id from public.leave_requests where user_id='06000000-0000-0000-0000-0000000000e1' and start_date=test.nmon(3)),'approved','')$$);
reset role;
select test.ok('Approved leave generates leave-time records (2 working days, 480 min each)',
  (select count(*) from public.leave_time_records r join public.leave_requests l on l.id=r.leave_request_id
   where l.user_id=:'E6' and l.start_date=test.nmon(3) and r.status='active') = 2
  and (select bool_and(leave_minutes=480 and leave_session='full') from public.leave_time_records r join public.leave_requests l on l.id=r.leave_request_id
       where l.user_id=:'E6' and l.start_date=test.nmon(3) and r.status='active'));
select test.ok('Approved leave consumes availability (0 available, 480 scheduled)',
  public.employee_working_minutes(:'E6', test.nmon(3)) = 480
  and public.employee_leave_minutes(:'E6', test.nmon(3)) = 480
  and public.employee_available_minutes(:'E6', test.nmon(3)) = 0);
-- duplicate synchronisation is idempotent
select test.noerr('Re-sync is idempotent', $$select public.sync_leave_time_records((select id from public.leave_requests where user_id='06000000-0000-0000-0000-0000000000e1' and start_date=test.nmon(3)), false)$$);
select test.ok('Duplicate synchronisation does not create duplicate records',
  (select count(*) from public.leave_time_records r join public.leave_requests l on l.id=r.leave_request_id
   where l.user_id=:'E6' and l.start_date=test.nmon(3) and r.status='active') = 2);

-- AM / PM half-day minutes (default 240/240 for E6)
reset role; select test.login(:'E6'); set role authenticated;
select test.noerr('E6 submits AM half-day leave',
  $$insert into public.leave_requests(user_id,type,start_date,end_date,half,reason,status)
    values (auth.uid(),'casual',test.nmon(4),test.nmon(4),'AM','Appt','pending')$$);
reset role; select test.login(:'M6'); set role authenticated;
select test.noerr('Manager approves AM half-day', $$select public.decide_leave((select id from public.leave_requests where user_id='06000000-0000-0000-0000-0000000000e1' and start_date=test.nmon(4)),'approved','')$$);
reset role;
select test.ok('Morning half-day leave records the AM session (240 min)',
  (select leave_session='AM' and leave_minutes=240 from public.leave_time_records r join public.leave_requests l on l.id=r.leave_request_id
   where l.user_id=:'E6' and l.start_date=test.nmon(4) and r.status='active'));
select test.ok('Afternoon still available after AM half-day (240 of 480)',
  public.employee_available_minutes(:'E6', test.nmon(4)) = 240);

reset role; select test.login(:'G6'); set role authenticated;
select test.noerr('G6 submits PM half-day leave',
  $$insert into public.leave_requests(user_id,type,start_date,end_date,half,reason,status)
    values (auth.uid(),'casual',test.nmon(4),test.nmon(4),'PM','Appt','pending')$$);
reset role; select test.login(:'M6'); set role authenticated;
select test.noerr('Manager approves PM half-day', $$select public.decide_leave((select id from public.leave_requests where user_id='06000000-0000-0000-0000-0000000000e3' and start_date=test.nmon(4)),'approved','')$$);
reset role;
select test.ok('Afternoon half-day leave records the PM session (240 min)',
  (select leave_session='PM' and leave_minutes=240 from public.leave_time_records r join public.leave_requests l on l.id=r.leave_request_id
   where l.user_id=:'G6' and l.start_date=test.nmon(4) and r.status='active'));

-- unequal-schedule half-day (F6: AM=180, PM=240) via a direct approved leave + sync
reset role; select test.logout();   -- act as the system (auth.uid() = NULL), bypassing triggers
insert into public.leave_requests(id, user_id, type, start_date, end_date, half, reason, status, approval_route, submitted_at)
values ('06000000-0000-0000-0000-0000000000b1', :'F6','casual', test.nmon(5), test.nmon(5), 'AM','x','approved','manager', now());
select public.sync_leave_time_records('06000000-0000-0000-0000-0000000000b1', false);
select test.ok('Unequal schedule: AM half-day consumes that schedule''s morning (180 min, not a hardcoded 4h)',
  (select leave_minutes=180 from public.leave_time_records where leave_request_id='06000000-0000-0000-0000-0000000000b1' and status='active'));

-- ===================================================================== WORK/LEAVE CONFLICTS
-- Use a backdated working day so logged-in work can be attempted on a leave day.
reset role; select test.logout(); update public.org_settings set timesheet_backdate_days = 20 where id;
-- E6: approved FULL-day leave on prev_wd(2)
insert into public.leave_requests(id, user_id, type, start_date, end_date, reason, status, approval_route, submitted_at)
values ('06000000-0000-0000-0000-0000000000b2', :'E6','annual', test.prev_wd(2), test.prev_wd(2), 'x','approved','manager', now());
select public.sync_leave_time_records('06000000-0000-0000-0000-0000000000b2', false);
-- G6: approved AM half-day on prev_wd(3)
insert into public.leave_requests(id, user_id, type, start_date, end_date, half, reason, status, approval_route, submitted_at)
values ('06000000-0000-0000-0000-0000000000b3', :'G6','casual', test.prev_wd(3), test.prev_wd(3), 'AM','x','approved','manager', now());
select public.sync_leave_time_records('06000000-0000-0000-0000-0000000000b3', false);

select test.login(:'E6'); set role authenticated;
select test.err('Scenario A: work on a full-day leave date is rejected',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values (auth.uid(), test.prev_wd(2), '06000000-0000-0000-0000-0000000000f1','Work','x','09:00','12:00',0)$$,
  'overlaps that leave|approved');
reset role; select test.login(:'G6'); set role authenticated;
select test.noerr('Scenario B: afternoon work is allowed during a morning half-day',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values (auth.uid(), test.prev_wd(3), '06000000-0000-0000-0000-0000000000f1','Work','PM work','14:00','16:00',0)$$);
select test.err('Scenario C: morning work overlapping a morning half-day is rejected',
  $$insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
    values (auth.uid(), test.prev_wd(3), '06000000-0000-0000-0000-0000000000f1','Work','AM work','09:00','11:00',0)$$,
  'overlaps that leave|morning');
reset role;

-- Scenario D: leave approved over pre-existing work -> conflict row, work preserved.
-- F6 logs the work first (as themselves, within the backdating window)...
select test.login(:'F6'); set role authenticated;
insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min)
values (auth.uid(), test.prev_wd(4), '06000000-0000-0000-0000-0000000000f1','Prior','Logged first','09:00','11:00',0);
-- ...then leave covering that day is approved (system sync), creating a conflict.
reset role; select test.logout();
insert into public.leave_requests(id, user_id, type, start_date, end_date, reason, status, approval_route, submitted_at)
values ('06000000-0000-0000-0000-0000000000b4', :'F6','annual', test.prev_wd(4), test.prev_wd(4), 'x','approved','manager', now());
select public.sync_leave_time_records('06000000-0000-0000-0000-0000000000b4', false);
select test.ok('Scenario D: an unresolved conflict is created when leave covers existing work',
  exists (select 1 from public.time_leave_conflicts where user_id=:'F6' and work_date=test.prev_wd(4) and status='open'));
select test.ok('Scenario D: existing work entry is PRESERVED unchanged',
  (select task='Prior' and status='draft' from public.time_entries where user_id=:'F6' and work_date=test.prev_wd(4)));
select test.ok('Conflict links the specific overlapping entry',
  exists (select 1 from public.time_leave_conflict_entries ce
          join public.time_leave_conflicts c on c.id=ce.conflict_id
          join public.time_entries t on t.id=ce.time_entry_id
          where c.user_id=:'F6' and c.work_date=test.prev_wd(4) and t.task='Prior'));

-- conflict resolution authorisation
select test.login(:'F6'); set role authenticated;
select test.err('Employee cannot resolve their own conflict',
  $$select public.resolve_time_leave_conflict((select id from public.time_leave_conflicts where user_id='06000000-0000-0000-0000-0000000000e2' and work_date=test.prev_wd(4)), 'accepted', 'mine')$$,
  'authorised approver');
reset role; select test.login(:'M6'); set role authenticated;
select test.noerr('Authorised approver resolves the conflict',
  $$select public.resolve_time_leave_conflict((select id from public.time_leave_conflicts where user_id='06000000-0000-0000-0000-0000000000e2' and work_date=test.prev_wd(4)), 'accepted', 'Kept the logged work; leave was corrected offline.')$$);
select test.ok('Conflict is now resolved with an audit trail',
  (select status='resolved' and resolved_by=:'M6' from public.time_leave_conflicts where user_id=:'F6' and work_date=test.prev_wd(4)));
reset role; update public.org_settings set timesheet_backdate_days = 0 where id;

-- ===================================================================== CANCELLATION WORKFLOW
reset role; select test.login(:'E6'); set role authenticated;
select test.noerr('E6 requests cancellation of future approved leave',
  $$select public.request_leave_cancellation((select id from public.leave_requests where user_id='06000000-0000-0000-0000-0000000000e1' and start_date=test.nmon(3)), 'Plans changed')$$);
select test.err('Duplicate pending cancellation is refused',
  $$select public.request_leave_cancellation((select id from public.leave_requests where user_id='06000000-0000-0000-0000-0000000000e1' and start_date=test.nmon(3)), 'again')$$,
  'already waiting');
select test.ok('A pending cancellation does not release the balance yet (records still active)',
  (select count(*) from public.leave_time_records r join public.leave_requests l on l.id=r.leave_request_id
   where l.user_id=auth.uid() and l.start_date=test.nmon(3) and r.status='active') = 2);
select test.err('E6 cannot decide their own cancellation',
  $$select public.decide_leave_cancellation((select id from public.leave_cancellation_requests where requested_by=auth.uid() and status='pending' limit 1),'approved','')$$,
  'your own');
reset role; select test.login(:'M6'); set role authenticated;
select test.noerr('Manager approves the cancellation',
  $$select public.decide_leave_cancellation((select id from public.leave_cancellation_requests where requested_by='06000000-0000-0000-0000-0000000000e1' and status='pending' limit 1),'approved','OK')$$);
reset role;
select test.ok('Approved cancellation sets leave to cancelled',
  (select status='cancelled' from public.leave_requests where user_id=:'E6' and start_date=test.nmon(3)));
select test.ok('Approved cancellation revokes the leave-time records',
  (select count(*) from public.leave_time_records r join public.leave_requests l on l.id=r.leave_request_id
   where l.user_id=:'E6' and l.start_date=test.nmon(3) and r.status='active') = 0
  and (select count(*) from public.leave_time_records r join public.leave_requests l on l.id=r.leave_request_id
       where l.user_id=:'E6' and l.start_date=test.nmon(3) and r.status='revoked') = 2);
select test.ok('Approved cancellation restores availability',
  public.employee_available_minutes(:'E6', test.nmon(3)) = 480);
-- rejected cancellation keeps the leave approved
reset role; select test.login(:'G6'); set role authenticated;
select test.noerr('G6 requests cancellation of PM half-day', $$select public.request_leave_cancellation((select id from public.leave_requests where user_id='06000000-0000-0000-0000-0000000000e3' and start_date=test.nmon(4)), 'maybe')$$);
reset role; select test.login(:'M6'); set role authenticated;
select test.noerr('Manager rejects the cancellation', $$select public.decide_leave_cancellation((select id from public.leave_cancellation_requests where requested_by='06000000-0000-0000-0000-0000000000e3' and status='pending' limit 1),'rejected','Too late')$$);
reset role;
select test.ok('Rejected cancellation keeps the leave approved and records active',
  (select status='approved' from public.leave_requests where user_id=:'G6' and start_date=test.nmon(4))
  and (select count(*) from public.leave_time_records r join public.leave_requests l on l.id=r.leave_request_id where l.user_id=:'G6' and l.start_date=test.nmon(4) and r.status='active') = 1);
-- started/past approved leave cannot be self-cancelled through the normal flow
reset role; select test.login(:'E6'); set role authenticated;
select test.err('Cannot request cancellation of leave that has already started',
  $$select public.request_leave_cancellation('06000000-0000-0000-0000-0000000000b2','past')$$, 'already started');
reset role;

-- ===================================================================== CROSS-YEAR BALANCE
reset role; select test.logout();
-- an approved cross-year annual leave for E6: last 2 working days of a year + first working days of next
insert into public.leave_requests(id, user_id, type, start_date, end_date, reason, status, approval_route, submitted_at)
values ('06000000-0000-0000-0000-0000000000c9', :'E6','annual','2027-12-30','2028-01-04','x','approved','manager', now());
select public.sync_leave_time_records('06000000-0000-0000-0000-0000000000c9', false);
select test.ok('Cross-year leave records absence in BOTH calendar years',
  (select count(*) from public.leave_time_records where leave_request_id='06000000-0000-0000-0000-0000000000c9' and status='active' and extract(year from work_date)=2027) > 0
  and (select count(*) from public.leave_time_records where leave_request_id='06000000-0000-0000-0000-0000000000c9' and status='active' and extract(year from work_date)=2028) > 0);
select test.ok('Cross-year leave is charged to each year independently',
  (select used from public._leave_balance(:'E6', 2027) where type='annual') = public.working_days('2027-12-30','2027-12-31')
  and (select used from public._leave_balance(:'E6', 2028) where type='annual') = public.working_days('2028-01-01','2028-01-04'));
select test.ok('Per-year parts sum to the request''s total working days',
  (select used from public._leave_balance(:'E6', 2027) where type='annual')
  + (select used from public._leave_balance(:'E6', 2028) where type='annual')
  = public.working_days('2027-12-30','2028-01-04'));
select test.ok('_leave_days_in_year isolates each year',
  public._leave_days_in_year('2027-12-30','2028-01-04','none', 99, 2027) = public.working_days('2027-12-30','2027-12-31')
  and public._leave_days_in_year('2027-12-30','2028-01-04','none', 99, 2029) = 0);

-- ===================================================================== BALANCE: PENDING vs APPROVED, HALF-DAY
reset role; select test.login(:'G6'); set role authenticated;
select test.ok('Balance separates approved, pending and remaining',
  (select used >= 0.5 and remaining = allocated - used - pending from public.leave_balance(auth.uid(), extract(year from test.nmon(4))::int) where type='casual'));
select test.ok('Half-day leave counts as 0.5 of the entitlement',
  (select used >= 0.5 from public.leave_balance(auth.uid(), extract(year from test.nmon(4))::int) where type='casual'));
-- opposite half-days on the SAME day do not clash (correct behaviour, not a double-book)
select test.noerr('Opposite half-day on an approved half-day does not clash',
  $$insert into public.leave_requests(user_id,type,start_date,end_date,half,reason,status)
    values (auth.uid(),'casual',test.nmon(4),test.nmon(4),'AM','other half','pending')$$);
-- double-spend guard: a second request overlapping an existing one is refused
select test.noerr('G6 submits a full-day casual leave on a clean day',
  $$insert into public.leave_requests(user_id,type,start_date,end_date,reason,status)
    values (auth.uid(),'casual',test.nmon(6),test.nmon(6),'trip','pending')$$);
select test.err('Overlapping second request is blocked (double-spend guard)',
  $$insert into public.leave_requests(user_id,type,start_date,end_date,reason,status)
    values (auth.uid(),'casual',test.nmon(6),test.nmon(6),'dup','pending')$$, 'overlaps');
reset role;

-- ===================================================================== TEAM CLASH + AVAILABILITY
reset role; select test.login(:'E6'); set role authenticated;
select test.ok('Team clash preview sees same-team colleagues (minimal info, no reasons)',
  (select (public.team_leave_clash(test.nmon(4), test.nmon(4), 'none') ->> 'affected')::int) >= 1);
select test.ok('Team clash preview exposes names/dates but never leave reasons',
  not (public.team_leave_clash(test.nmon(4), test.nmon(4), 'none')::text ilike '%reason%'));
reset role; select test.login(:'N6'); set role authenticated;  -- employee with no manager
select test.ok('A person with no manager sees no team clashes',
  (select (public.team_leave_clash(public.org_today(), public.org_today()+10, 'none') ->> 'affected')::int) = 0);
reset role; select test.login(:'M6'); set role authenticated;
select test.ok('Manager availability RPC returns their direct reports',
  (select count(*) from public.team_availability(test.nmon(4)) where user_id in (:'E6', :'F6', :'G6')) = 3);
select test.ok('Availability RPC marks PM half-day correctly (G6 on nmon(4))',
  (select pm_leave and not full_leave and available_minutes = 240 from public.team_availability(test.nmon(4)) where user_id = :'G6'));
reset role; select test.login(:'E6'); set role authenticated;
select test.ok('A non-manager only sees themselves in the availability RPC',
  (select array_agg(user_id) from public.team_availability(public.org_today())) = array[:'E6'::uuid]);
reset role; select test.login(:'H6'); set role authenticated;
select test.ok('HR availability RPC is organisation-wide',
  (select count(*) from public.team_availability(public.org_today())) >= 6);
reset role;

-- ===================================================================== SECURITY
select test.login(:'E6'); set role authenticated;
select test.err('Employee cannot forge a system leave-time record',
  $$insert into public.leave_time_records(leave_request_id,user_id,work_date,leave_type,leave_session,leave_minutes)
    values ((select id from public.leave_requests where user_id=auth.uid() limit 1), auth.uid(), public.org_today(),'annual','full',480)$$,
  'permission denied');
select test.err('Employee cannot write a conflict row directly',
  $$insert into public.time_leave_conflicts(user_id,work_date) values (auth.uid(), public.org_today())$$, 'permission denied');
select test.err('Employee cannot insert a cancellation row directly',
  $$insert into public.leave_cancellation_requests(leave_request_id,requested_by,request_reason) values ((select id from public.leave_requests where user_id=auth.uid() limit 1), auth.uid(),'x')$$, 'permission denied');
select test.err('Employee cannot write a schedule override directly',
  $$insert into public.employee_work_schedules(user_id,effective_from,work_days,day_start_min,break_start_min,break_end_min,day_end_min) values (auth.uid(), public.org_today(), array[1,2,3,4,5]::smallint[],540,780,840,1080)$$,
  'permission denied');
select test.err('Employee cannot read the org reconciliation report',
  $$select public.leave_sync_report()$$, 'not allowed');
select test.ok('Employee cannot read a colleague''s leave-time records (RLS)',
  (select count(*) from public.leave_time_records where user_id=:'G6') = 0);
select test.err('Employee cannot set approval_route on a cancellation (no such client path)',
  $$update public.leave_cancellation_requests set approval_route='hr'$$, 'permission denied');
reset role;
select test.login(:'F6'); set role authenticated;
select test.err('A colleague (not an approver) cannot decide a cancellation',
  $$select public.decide_leave_cancellation((select id from public.leave_cancellation_requests limit 1),'approved','x')$$, 'not allowed|line manager|HR|not found');
reset role;

-- ===================================================================== DASHBOARD / PROJECT EFFORT
select test.login(:'H6'); set role authenticated;
select test.ok('leave_sync_report is available to HR and reports open conflicts',
  (select (public.leave_sync_report() ->> 'open_conflicts')::int) >= 0
  and (select (public.leave_sync_report() ->> 'active_leave_records')::int) > 0);
reset role;
select test.ok('Leave hours never enter time_entries (no fake leave projects)',
  not exists (select 1 from public.projects where code ilike '%leave%' or name ilike '%annual leave%'));
select test.ok('Project effort (project_hours) counts only logged work, never leave',
  (select coalesce(approved_hours,0) from public.project_hours() where project_id=:'PR6')
   = coalesce((select sum(extract(epoch from (end_time-start_time))/3600 - break_min/60.0)
               from public.time_entries where project_id=:'PR6' and status='approved'), 0));

\o
\echo ===== UPDATE 0006 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more update 0006 tests failed.';
  end if;
end $$;
