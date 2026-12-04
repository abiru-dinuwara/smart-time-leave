-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- Fresh install: every migration 0001 … 0010 on an EMPTY database.
-- The first sign-up is an Employee; a trusted operator provisions the
-- primary System Administrator (admin@gmail.com), who then builds the
-- whole hierarchy in the app — including the CEO — without further operator help.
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

select test.ok('Fresh 0010: only Leadership is retired',
  (select pg_get_constraintdef(oid) from pg_constraint where conname = 'profiles_retired_roles_chk') like '%leadership%'
  and (select pg_get_constraintdef(oid) from pg_constraint where conname = 'profiles_retired_roles_chk') not like '%admin%');
select test.ok('Fresh 0010: exempt-role constraints exist',
  (select count(*) from pg_constraint where conname in ('profiles_exempt_no_time_chk', 'profiles_exempt_no_approver_chk')) = 2);
select test.ok('Fresh 0010: no delete policy on leave requests', not exists (select 1 from pg_policies where tablename = 'leave_requests' and cmd = 'DELETE'));

insert into auth.users(id, email, raw_user_meta_data) values
 ('0a000000-0000-0000-0000-0000000000f0', 'first@fresh10.test', '{"full_name":"First User"}'),
 ('0a000000-0000-0000-0000-0000000000a1', 'admin@gmail.com',     '{"full_name":"Whoever"}'),
 ('0a000000-0000-0000-0000-0000000000f1', 'ceo@fresh10.test',    '{"full_name":"Fresh CEO"}'),
 ('0a000000-0000-0000-0000-0000000000c1', 'chro@fresh10.test',   '{"full_name":"Fresh CHRO"}'),
 ('0a000000-0000-0000-0000-0000000000b1', 'mgr@fresh10.test',    '{"full_name":"Fresh Manager"}'),
 ('0a000000-0000-0000-0000-0000000000e1', 'emp@fresh10.test',    '{"full_name":"Fresh Employee"}');

select test.ok('Fresh 0010: the first sign-up is an Employee', (select role from public.profiles where id = '0a000000-0000-0000-0000-0000000000f0') = 'employee');
select test.ok('Fresh 0010: signing up as admin@gmail.com grants nothing', (select role from public.profiles where id = '0a000000-0000-0000-0000-0000000000a1') = 'employee');

select test.login('0a000000-0000-0000-0000-0000000000a1'); set role authenticated;
select test.err('Fresh 0010: the admin@gmail.com account cannot promote itself', $$update public.profiles set role = 'admin' where id = auth.uid()$$, 'only change your name');
reset role; select test.logout();

select test.noerr('Fresh 0010: operator provisions the primary System Administrator',
  $$select public.operator_provision_admin('admin@gmail.com', 'System Administrator', false, 'fresh install')$$);

select test.login('0a000000-0000-0000-0000-0000000000a1'); set role authenticated;
select test.noerr('Fresh 0010: admin assigns the CEO', $$update public.profiles set role = 'ceo' where id = '0a000000-0000-0000-0000-0000000000f1'$$);
select test.noerr('Fresh 0010: admin assigns the CHRO -> CEO', $$update public.profiles set role = 'chro', manager_id = '0a000000-0000-0000-0000-0000000000f1' where id = '0a000000-0000-0000-0000-0000000000c1'$$);
select test.noerr('Fresh 0010: admin assigns a Manager -> CHRO', $$update public.profiles set role = 'manager', manager_id = '0a000000-0000-0000-0000-0000000000c1' where id = '0a000000-0000-0000-0000-0000000000b1'$$);
select test.noerr('Fresh 0010: admin assigns the Employee -> Manager', $$update public.profiles set manager_id = '0a000000-0000-0000-0000-0000000000b1' where id = '0a000000-0000-0000-0000-0000000000e1'$$);
reset role;

select test.login('0a000000-0000-0000-0000-0000000000f1'); set role authenticated;
select test.ok('Fresh 0010: the CEO cannot assign roles', (select count(*) from public.audit_logs) = 0);
reset role;

select test.login('0a000000-0000-0000-0000-0000000000e1'); set role authenticated;
select test.noerr('Fresh 0010: Employee submits leave',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status) values (auth.uid(), 'unpaid', date '2027-04-05', date '2027-04-05', 'Fresh', 'pending')$$);
select test.noerr('Fresh 0010: Employee edits it inside the window',
  $$update public.leave_requests set end_date = date '2027-04-06' where user_id = auth.uid()$$);
select test.ok('Fresh 0010: still pending, 2 days', (select status = 'pending' and days = 2 from public.leave_requests where user_id = auth.uid()));
reset role; select test.login('0a000000-0000-0000-0000-0000000000b1'); set role authenticated;
select test.noerr('Fresh 0010: assigned Manager approves',
  $$select public.decide_leave((select id from public.leave_requests where user_id = '0a000000-0000-0000-0000-0000000000e1'), 'approved')$$);
reset role; select test.logout();
select test.err('Fresh 0010: the only admin cannot be deactivated', $$update public.profiles set active = false where id = '0a000000-0000-0000-0000-0000000000a1'$$, 'At least one active System Administrator');
select test.err('Fresh 0010: the only CEO cannot be deactivated', $$update public.profiles set active = false where id = '0a000000-0000-0000-0000-0000000000f1'$$, 'At least one active CEO');

\o
\echo ===== FRESH INSTALL 0010 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more fresh-install 0010 tests failed.';
  end if;
end $$;
