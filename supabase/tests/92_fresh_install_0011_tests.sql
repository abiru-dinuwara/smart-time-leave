-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- Fresh install: every migration 0001 … 0011 on an EMPTY database.
-- Proves 0011 needs no existing data, the first sign-up is still an
-- Employee, the primary System Administrator is provisioned by the same
-- operator mechanism, and the revision-checked workflows run end to end.
-- Uses the real clock, so every weekday is made a working day first.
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

select test.ok('Fresh 0011: leave_consumption exists and is empty', (select count(*) from public.leave_consumption) = 0);
select test.ok('Fresh 0011: only the revision-checked decision RPCs exist',
  to_regprocedure('public.decide_leave(uuid,text,text,jsonb)') is null
  and to_regprocedure('public.decide_timesheet_day(uuid,date,text,text)') is null
  and to_regprocedure('public.decide_leave(uuid,text,text,integer)') is not null
  and to_regprocedure('public.decide_timesheet_day(uuid,date,text,text,integer)') is not null);
select test.ok('Fresh 0011: all staged constraints were added on the empty database',
  (select count(*) from pg_constraint where conname like any (array['%_len_chk', 'projects_name_chk', 'projects_dates_chk', 'org_settings_name_chk', 'holidays_name_chk', 'time_entries_break_max_chk'])) = 16);
select test.ok('Fresh 0011: unique email index exists', to_regclass('public.profiles_email_lower_key') is not null);
select test.ok('Fresh 0011: the preflight report is empty', not exists (select 1 from public.qa_0011_preflight() where category <> 'no_approver'));

update public.org_settings set work_days = '{1,2,3,4,5,6,7}' where id;

insert into auth.users(id, email, raw_user_meta_data) values
 ('0b000000-0000-0000-0000-0000000000f0', 'first@fresh11.test', '{"full_name":"First User"}'),
 ('0b000000-0000-0000-0000-0000000000a1', 'admin@gmail.com',     '{"full_name":"Whoever"}'),
 ('0b000000-0000-0000-0000-0000000000f1', 'ceo@fresh11.test',    '{"full_name":"Fresh CEO"}'),
 ('0b000000-0000-0000-0000-0000000000c1', 'chro@fresh11.test',   '{"full_name":"Fresh CHRO"}'),
 ('0b000000-0000-0000-0000-0000000000b1', 'mgr@fresh11.test',    '{"full_name":"Fresh Manager"}'),
 ('0b000000-0000-0000-0000-0000000000e1', 'emp@fresh11.test',    '{"full_name":"Fresh Employee"}');
select test.ok('Fresh 0011: the first sign-up is an Employee', (select role from public.profiles where id = '0b000000-0000-0000-0000-0000000000f0') = 'employee');
select test.ok('Fresh 0011: signing up as admin@gmail.com grants nothing', (select role from public.profiles where id = '0b000000-0000-0000-0000-0000000000a1') = 'employee');
select test.err('Fresh 0011: a second account with the same email (different case) is refused',
  $$insert into public.profiles(id, email, full_name) values (gen_random_uuid(), 'EMP@fresh11.test', 'Dup')$$, 'duplicate key|unique');

select test.noerr('Fresh 0011: operator provisions the primary System Administrator',
  $$select public.operator_provision_admin('admin@gmail.com', 'System Administrator', false, 'fresh install')$$);
select test.login('0b000000-0000-0000-0000-0000000000a1'); set role authenticated;
select test.noerr('Fresh 0011: admin builds the hierarchy',
  $$update public.profiles set role = 'ceo' where id = '0b000000-0000-0000-0000-0000000000f1';
    update public.profiles set role = 'chro', manager_id = '0b000000-0000-0000-0000-0000000000f1' where id = '0b000000-0000-0000-0000-0000000000c1';
    update public.profiles set role = 'manager', manager_id = '0b000000-0000-0000-0000-0000000000c1' where id = '0b000000-0000-0000-0000-0000000000b1';
    update public.profiles set manager_id = '0b000000-0000-0000-0000-0000000000b1' where id = '0b000000-0000-0000-0000-0000000000e1'$$);
reset role; select test.logout();
insert into public.projects(id, code, name) values ('0b000000-0000-0000-0000-0000000001f1', 'FRESH11', 'Fresh project');
insert into public.project_members(project_id, employee_id) values ('0b000000-0000-0000-0000-0000000001f1', '0b000000-0000-0000-0000-0000000000e1');

-- leave: submit, edit (revision 2), stale decision refused, current decision approved, snapshot made
select test.login('0b000000-0000-0000-0000-0000000000e1'); set role authenticated;
select test.noerr('Fresh 0011: Employee submits leave',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status) values (auth.uid(), 'annual', public.org_today() + 30, public.org_today() + 30, 'Fresh', 'pending')$$);
select test.noerr('Fresh 0011: Employee extends it inside the window',
  $$update public.leave_requests set end_date = public.org_today() + 31 where user_id = auth.uid()$$);
select test.ok('Fresh 0011: 2 days at revision 2', (select days = 2 and revision = 2 from public.leave_requests where user_id = auth.uid()));
reset role; select test.login('0b000000-0000-0000-0000-0000000000b1'); set role authenticated;
select test.err('Fresh 0011: decision on revision 1 is refused',
  $$select public.decide_leave((select id from public.leave_requests where user_id = '0b000000-0000-0000-0000-0000000000e1'), 'approved', '', 1)$$, 'edited by the requester');
select test.noerr('Fresh 0011: decision on revision 2 succeeds',
  $$select public.decide_leave((select id from public.leave_requests where user_id = '0b000000-0000-0000-0000-0000000000e1'), 'approved', '', 2)$$);
reset role; select test.logout();
select test.ok('Fresh 0011: the approval created a consumption snapshot',
  (select sum(days) from public.leave_consumption where user_id = '0b000000-0000-0000-0000-0000000000e1' and status = 'active' and basis = 'approval_snapshot') = 2);

-- timesheet: log, submit, approve with the revision
select test.login('0b000000-0000-0000-0000-0000000000e1'); set role authenticated;
select test.noerr('Fresh 0011: Employee logs time today',
  $$insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min)
    values (auth.uid(), public.org_today(), '0b000000-0000-0000-0000-0000000001f1', 'Build', 'Fresh install work', '09:00', '11:00', 0)$$);
select test.noerr('Fresh 0011: Employee submits the day', $$select public.submit_timesheet_day(public.org_today())$$);
reset role; select test.login('0b000000-0000-0000-0000-0000000000b1'); set role authenticated;
select test.noerr('Fresh 0011: Manager approves the reviewed revision',
  $$select public.decide_timesheet_day('0b000000-0000-0000-0000-0000000000e1', public.org_today(), 'approved', '',
      (select revision from public.daily_timesheets where user_id = '0b000000-0000-0000-0000-0000000000e1' and work_date = public.org_today()))$$);
reset role; select test.logout();
select test.ok('Fresh 0011: the timesheet is approved', (select status from public.daily_timesheets where user_id = '0b000000-0000-0000-0000-0000000000e1') = 'approved');
select test.err('Fresh 0011: the only admin cannot be deactivated', $$update public.profiles set active = false where id = '0b000000-0000-0000-0000-0000000000a1'$$, 'At least one active System Administrator');

\o
\echo ===== FRESH INSTALL 0011 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more fresh-install 0011 tests failed.';
  end if;
end $$;
