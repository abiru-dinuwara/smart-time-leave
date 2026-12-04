-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- Fresh install: every migration 0001 … 0009 on an EMPTY database.
-- Checks that the first sign-up is no longer an administrator and that the
-- trusted-operator provisioning path (CEO -> CHRO -> Manager -> Employee) works.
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

select test.ok('Fresh install: no profile holds a retired role',
  not exists (select 1 from public.profiles where role in ('leadership', 'admin')));
select test.ok('Fresh install: hierarchy constraints exist',
  (select count(*) from pg_constraint where conname in ('profiles_retired_roles_chk', 'profiles_ceo_no_time_chk', 'profiles_ceo_no_approver_chk')) = 3);
select test.ok('Fresh install: the mapping plan is empty and applied nothing',
  (select count(*) from public.role_migration_plan) = 0);

insert into auth.users(id, email, raw_user_meta_data) values
 ('09000000-0000-0000-0000-0000000000f1', 'first@fresh.test', '{"full_name":"First User"}'),
 ('09000000-0000-0000-0000-0000000000c1', 'chro@fresh.test',  '{"full_name":"Fresh CHRO"}'),
 ('09000000-0000-0000-0000-0000000000b1', 'mgr@fresh.test',   '{"full_name":"Fresh Manager"}'),
 ('09000000-0000-0000-0000-0000000000e1', 'emp@fresh.test',   '{"full_name":"Fresh Employee"}');

select test.ok('51 The first sign-up is an Employee, not an administrator',
  (select role from public.profiles where id = '09000000-0000-0000-0000-0000000000f1') = 'employee');
select test.ok('51 Every sign-up is an Employee', (select bool_and(role = 'employee') from public.profiles));

-- a signed-in user cannot provision anyone
select test.login('09000000-0000-0000-0000-0000000000f1'); set role authenticated;
select test.err('A signed-in user cannot make themselves CEO',
  $$update public.profiles set role = 'ceo' where id = auth.uid()$$, 'only change your name');
select test.err('A signed-in user cannot call operator provisioning',
  $$select public.operator_set_role(auth.uid(), 'ceo')$$, 'permission denied');
reset role; select test.logout();

-- trusted operator (SQL editor) provisions the top of the hierarchy
select test.noerr('Operator provisions the first CEO',
  $$select public.operator_set_role('09000000-0000-0000-0000-0000000000f1', 'ceo', null, 'Initial setup')$$);
select test.ok('CEO does not track time', (select not tracks_time from public.profiles where id = '09000000-0000-0000-0000-0000000000f1'));

-- the CEO then assigns non-CEO roles in the app
select test.login('09000000-0000-0000-0000-0000000000f1'); set role authenticated;
select test.noerr('CEO assigns the CHRO role and approver',
  $$update public.profiles set role = 'chro', manager_id = '09000000-0000-0000-0000-0000000000f1' where id = '09000000-0000-0000-0000-0000000000c1'$$);
select test.noerr('CEO assigns a Manager under the CHRO',
  $$update public.profiles set role = 'manager', manager_id = '09000000-0000-0000-0000-0000000000c1' where id = '09000000-0000-0000-0000-0000000000b1'$$);
select test.noerr('CEO assigns the Employee to the Manager',
  $$update public.profiles set manager_id = '09000000-0000-0000-0000-0000000000b1' where id = '09000000-0000-0000-0000-0000000000e1'$$);
select test.err('CEO cannot create another CEO in the app',
  $$update public.profiles set role = 'ceo', manager_id = null where id = '09000000-0000-0000-0000-0000000000e1'$$, 'trusted database operator');
reset role;

-- one round trip through the hierarchy
select test.login('09000000-0000-0000-0000-0000000000e1'); set role authenticated;
select test.noerr('Employee submits leave',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status)
    values (auth.uid(), 'unpaid', date '2027-04-05', date '2027-04-05', 'Fresh', 'pending')$$);
select test.ok('Routed to the Manager', (select approval_route from public.leave_requests where user_id = auth.uid()) = 'manager');
reset role; select test.login('09000000-0000-0000-0000-0000000000b1'); set role authenticated;
select test.noerr('Assigned Manager approves',
  $$select public.decide_leave((select id from public.leave_requests where user_id = '09000000-0000-0000-0000-0000000000e1'), 'approved', '')$$);
select test.noerr('Manager submits leave',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status)
    values (auth.uid(), 'unpaid', date '2027-04-06', date '2027-04-06', 'Fresh', 'pending')$$);
reset role; select test.login('09000000-0000-0000-0000-0000000000f1'); set role authenticated;
select test.err('CEO cannot approve a Manager',
  $$select public.decide_leave((select id from public.leave_requests where user_id = '09000000-0000-0000-0000-0000000000b1'), 'approved', '')$$, 'assigned CHRO');
reset role; select test.login('09000000-0000-0000-0000-0000000000c1'); set role authenticated;
select test.noerr('Assigned CHRO approves the Manager',
  $$select public.decide_leave((select id from public.leave_requests where user_id = '09000000-0000-0000-0000-0000000000b1'), 'approved', '')$$);
reset role; select test.logout();
select test.err('The only CEO cannot be deactivated',
  $$update public.profiles set active = false where id = '09000000-0000-0000-0000-0000000000f1'$$, 'At least one active CEO');

\o
\echo ===== FRESH INSTALL RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more fresh-install tests failed.';
  end if;
end $$;
