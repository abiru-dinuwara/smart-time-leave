-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0010 regression suite: eight roles, System Administrator,
-- CEO permission corrections, 30-minute pending-leave editing, no deletion.
-- Runs against the populated database AFTER 0010 (realistic upgrade from 0009).
-- Numbers in test names refer to docs/UPDATE-0010.md § Testing (1–73).
-- =====================================================================
do $guard$
begin
  if to_regclass('test.results') is null
     or exists (select 1 from pg_roles where rolname in ('supabase_admin', 'supabase_auth_admin')) then
    raise exception 'Run this test only against the temporary local test database.';
  end if;
end $guard$;

-- Fixture IDs: 10000000-0000-0000-0000-0000000000<xx>
--   a1 primary admin (admin@gmail.com)   a2 admin 2   a3 admin 3 (deactivated)
--   f1 CEO   c1 CHRO -> f1   b1 MGR -> c1   b2 MGR2 -> c1   9a HR -> c1
--   d1 LEAD -> b1   9b PM -> b1   e1 EMP -> b1   e2 EMP2 -> b2   e4 EMP4 -> b1 (conversion)
--   9c role-assignment target   9d account created by the admin
create or replace function test.v(p text) returns uuid language sql immutable as $$
  select ('10000000-0000-0000-0000-0000000000' || p)::uuid
$$;
create or replace function test.d10(k int) returns date language sql immutable as $$
  select date '2027-03-01' + 7 * k     -- Mondays
$$;
-- rows affected by a statement (RLS filters silently, so "0 rows" = refused)
create or replace function test.rows(p_sql text) returns int language plpgsql as $$
declare n int;
begin
  execute p_sql;
  get diagnostics n = row_count;
  return n;
end $$;
create or replace function test.lv10(p_user uuid, p_start date) returns uuid
language sql stable security definer set search_path = '' as $$
  select id from public.leave_requests where user_id = p_user and start_date = p_start order by created_at desc limit 1
$$;
create or replace function test.lrow(p_id uuid) returns public.leave_requests
language sql stable security definer set search_path = '' as $$
  select * from public.leave_requests where id = p_id
$$;
create or replace function test.req10(p_type text, p_start date, p_end date, p_half text default 'none') returns void language sql as $$
  insert into public.leave_requests(user_id, type, start_date, end_date, half, reason, status)
  values (auth.uid(), p_type::public.leave_type, p_start, p_end, p_half, 'Private reason ' || p_start, 'pending')
$$;
create or replace function test.log10(p_start time, p_end time) returns void language sql as $$
  insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min)
  values (auth.uid(), public.org_today(), '10000000-0000-0000-0000-0000000001f1', 'Work', 'Test work', p_start, p_end, 0)
$$;
create or replace function test.sheet10(p_user uuid) returns text
language sql stable security definer set search_path = '' as $$
  select approval_route from public.daily_timesheets where user_id = p_user and work_date = public.org_today()
$$;
create or replace function test.notif10(p_user uuid, p_like text) returns int
language sql stable security definer set search_path = '' as $$
  select count(*)::int from public.notifications where user_id = p_user and text like p_like
$$;
create or replace function test.audit10(p_action text, p_like text default '%') returns int
language sql stable security definer set search_path = '' as $$
  select count(*)::int from public.audit_logs where action = p_action and detail ilike p_like
$$;
-- Simulate the passage of time: move a request's deadline (superuser only, triggers bypassed).
create or replace function test.set_deadline(p_leave uuid, p_until timestamptz) returns void language plpgsql as $$
begin
  perform set_config('session_replication_role', 'replica', true);
  update public.leave_requests set edit_until = p_until where id = p_leave;
  perform set_config('session_replication_role', 'origin', true);
end $$;
create or replace function test.expected(p_leave uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('type', type, 'start_date', start_date, 'end_date', end_date, 'half', half, 'reason_md5', md5(coalesce(reason, '')))
  from public.leave_requests where id = p_leave
$$;
grant execute on all functions in schema test to authenticated;

\o /dev/null
truncate test.results;
reset role; select test.logout();

-- ===================================================================== SETUP (trusted operator)
update public.org_settings set allowed_email_domain = 'u10.test' where id;
update public.leave_policies set days_per_year = 5 where type = 'casual';

insert into auth.users(id, email, raw_user_meta_data) values
 (test.v('a2'), 'admin2@u10.test', '{"full_name":"Abe Admin10"}'),
 (test.v('a3'), 'admin3@u10.test', '{"full_name":"Ari Admin10"}'),
 (test.v('f1'), 'ceo@u10.test',    '{"full_name":"Cyra CEO10"}'),
 (test.v('c1'), 'chro@u10.test',   '{"full_name":"Cleo CHRO10"}'),
 (test.v('b1'), 'mgr@u10.test',    '{"full_name":"Max Mgr10"}'),
 (test.v('b2'), 'mgr2@u10.test',   '{"full_name":"Mia Mgr10"}'),
 (test.v('9a'), 'hr@u10.test',     '{"full_name":"Hal HR10"}'),
 (test.v('d1'), 'lead@u10.test',   '{"full_name":"Lia Lead10"}'),
 (test.v('9b'), 'pm@u10.test',     '{"full_name":"Pia PM10"}'),
 (test.v('e1'), 'emp@u10.test',    '{"full_name":"Eve Emp10"}'),
 (test.v('e2'), 'emp2@u10.test',   '{"full_name":"Eli Emp10"}'),
 (test.v('e4'), 'emp4@u10.test',   '{"full_name":"Ed Emp10"}'),
 (test.v('9c'), 'target@u10.test', '{"full_name":"Tia Target10", "role":"admin"}');

select test.ok('Sign-up metadata cannot set a role (role "admin" in metadata is ignored)',
  (select role from public.profiles where id = test.v('9c')) = 'employee');
select test.ok('No profile was promoted to System Administrator by the migration',
  not exists (select 1 from public.profiles where role = 'admin'));

select test.noerr('Operator: CEO',  $$select public.operator_set_role(test.v('f1'), 'ceo')$$);
select test.noerr('Operator: CHRO -> CEO', $$select public.operator_set_role(test.v('c1'), 'chro', test.v('f1'))$$);
select test.noerr('Operator: Managers -> CHRO', $$select public.operator_set_role(test.v('b1'), 'manager', test.v('c1')),
                                                         public.operator_set_role(test.v('b2'), 'manager', test.v('c1'))$$);
select test.noerr('Operator: HR -> CHRO', $$select public.operator_set_role(test.v('9a'), 'hr', test.v('c1'))$$);
select test.noerr('Operator: Leader, PM, Employees -> Managers',
  $$select public.operator_set_role(test.v('d1'), 'leader', test.v('b1')), public.operator_set_role(test.v('9b'), 'pm', test.v('b1')),
           public.operator_set_role(test.v('e1'), 'employee', test.v('b1')), public.operator_set_role(test.v('e2'), 'employee', test.v('b2')),
           public.operator_set_role(test.v('e4'), 'employee', test.v('b1'))$$);

insert into public.projects(id, code, name, pm_id, planned_hours)
values ('10000000-0000-0000-0000-0000000001f1', 'PRJ10', 'Project 10', test.v('9b'), 100);
insert into public.project_members(project_id, employee_id)
select '10000000-0000-0000-0000-0000000001f1', unnest(array[test.v('e1'), test.v('d1'), test.v('9b'), test.v('b1'), test.v('9a'), test.v('c1')]);

-- ===================================================================== PROVISIONING admin@gmail.com
select test.err('P1 admin@gmail.com cannot sign up while the domain rule forbids it',
  $$insert into auth.users(id, email) values (test.v('a1'), 'admin@gmail.com')$$, 'limited to @u10.test');
select test.err('P2 Provisioning refuses when no Auth account exists',
  $$select public.operator_provision_admin('admin@gmail.com')$$, 'No Supabase Authentication account');
select test.ok('P3 Preflight reports the missing account and the domain conflict',
  (select count(*) filter (where not ok) from public.admin_provisioning_preflight('admin@gmail.com')) = 2);
select test.noerr('P4 Operator grants a single-use domain exception',
  $$select public.operator_allow_signup('admin@gmail.com', 'Primary System Administrator — test ticket', interval '10 minutes')$$);
select test.noerr('P5 The Auth account can now be created (same id is kept)',
  $$insert into auth.users(id, email, raw_user_meta_data) values (test.v('a1'), 'ADMIN@gmail.com', '{"full_name":"Someone"}')$$);
select test.ok('P6 The new account is an ordinary Employee until provisioned',
  (select role = 'employee' from public.profiles where id = test.v('a1')));
select test.ok('P7 The exception is single-use',
  (select used_at is not null from public.signup_provisioning_allowance where email = 'admin@gmail.com'));
select test.err('P8 A second sign-up with another non-domain address is still refused',
  $$insert into auth.users(email) values ('other@gmail.com')$$, 'limited to @u10.test');
select test.noerr('P9 Operator provisions the primary System Administrator',
  $$select public.operator_provision_admin('admin@gmail.com', 'System Administrator', false, 'test')$$);
select test.ok('P10 Primary admin: role admin, active, tracks_time false, no approver, id preserved',
  (select role = 'admin' and active and not tracks_time and manager_id is null and full_name = 'System Administrator'
   from public.profiles where id = test.v('a1')));
select test.ok('P11 Provisioning is audited', test.audit10('System Administrator provisioned', '%admin@gmail.com%') = 1);
select test.noerr('P12 Provisioning again is a no-op', $$select public.operator_provision_admin('admin@gmail.com')$$);
select test.ok('P13 No duplicate account', (select count(*) from auth.users where lower(email) = 'admin@gmail.com') = 1);
select test.err('P14 An account with history needs explicit confirmation',
  $$select public.operator_provision_admin('mgr@u10.test')$$, 'already exists with history');

select test.login(test.v('e1')); set role authenticated;
select test.err('P15 App users cannot provision administrators',
  $$select public.operator_provision_admin('emp@u10.test')$$, 'permission denied');
select test.err('P16 App users cannot grant sign-up exceptions',
  $$select public.operator_allow_signup('x@gmail.com', 'x')$$, 'permission denied');
select test.err('P17 App users cannot read the allowance table',
  $$select * from public.signup_provisioning_allowance$$, 'permission denied');
reset role; select test.logout();

-- ===================================================================== 1–4 ROLES / SIGN-IN
select test.ok('1 Exactly eight active application roles',
  (select array_agg(e.enumlabel::text order by e.enumlabel) from pg_enum e join pg_type t on t.oid = e.enumtypid
   where t.typname = 'app_role' and e.enumlabel <> 'leadership')
  = array['admin', 'ceo', 'chro', 'employee', 'hr', 'leader', 'manager', 'pm']);
select test.err('2 Leadership remains retired',
  $$select public.operator_set_role(test.v('9c'), 'leadership')$$, 'retired|profiles_retired_roles_chk');

select test.login(test.v('a1')); set role authenticated;
select test.ok('3 An active admin is a member with the admin role', public.is_member() and public.me_role() = 'admin' and public.is_active_admin());

-- ===================================================================== 6–13 ROLE ASSIGNMENT (admin)
select test.noerr('6 Admin assigns Employee (with a Manager)',
  $$update public.profiles set role = 'employee', manager_id = test.v('b1') where id = test.v('9c')$$);
select test.noerr('7 Admin assigns Team Leader', $$update public.profiles set role = 'leader' where id = test.v('9c')$$);
select test.ok('7 Team Leader keeps the valid Manager', (select manager_id = test.v('b1') from public.profiles where id = test.v('9c')));
select test.noerr('8 Admin assigns Project Manager', $$update public.profiles set role = 'pm' where id = test.v('9c')$$);
select test.noerr('9 Admin assigns Manager (with a CHRO)', $$update public.profiles set role = 'manager', manager_id = test.v('c1') where id = test.v('9c')$$);
select test.noerr('10 Admin assigns HR', $$update public.profiles set role = 'hr' where id = test.v('9c')$$);
select test.noerr('11 Admin assigns CHRO (with a CEO)', $$update public.profiles set role = 'chro', manager_id = test.v('f1') where id = test.v('9c')$$);
select test.noerr('12 Admin assigns CEO', $$update public.profiles set role = 'ceo', manager_id = null where id = test.v('9c')$$);
select test.ok('12 New CEO: no approver, no time tracking', (select manager_id is null and not tracks_time from public.profiles where id = test.v('9c')));
select test.noerr('12 Admin removes CEO access again (another CEO remains)', $$update public.profiles set role = 'chro', manager_id = test.v('f1') where id = test.v('9c')$$);
select test.noerr('13 Admin assigns another System Administrator', $$update public.profiles set role = 'admin', manager_id = null where id = test.v('a2')$$);
select test.noerr('13 Admin assigns a third System Administrator', $$update public.profiles set role = 'admin' where id = test.v('a3')$$);
select test.ok('Role changes are audited with previous and new values',
  test.audit10('CEO role assigned', '%Tia Target10%CHRO -> CEO%') = 1
  and test.audit10('CHRO role assigned', '%Tia Target10%HR -> CHRO%') = 1
  and test.audit10('System Administrator role assigned', '%Abe Admin10%') = 1);
select test.ok('Role changes are attributed to the administrator',
  (select bool_and(actor_id = test.v('a1') and actor_name = 'System Administrator') from public.audit_logs where action = 'CEO role assigned' and detail like '%Tia%'));

-- ===================================================================== 14–17 REPORTING / ACTIVATION
select test.noerr('14 Admin changes a reporting assignment', $$update public.profiles set manager_id = test.v('b2') where id = test.v('e4')$$);
select test.ok('14 Reporting change audited', test.audit10('Reporting approver changed', '%Ed Emp10%Max Mgr10 -> Mia Mgr10%') = 1);
select test.noerr('14 ...and back', $$update public.profiles set manager_id = test.v('b1') where id = test.v('e4')$$);
select test.err('15 Employee -> CHRO approver is rejected', $$update public.profiles set manager_id = test.v('c1') where id = test.v('e4')$$, 'must be assigned to an active Manager');
select test.err('15 Self-assignment is rejected', $$update public.profiles set manager_id = test.v('b1') where id = test.v('b1')$$, 'own approver|manager_id');
select test.err('15 A System Administrator can never be a business approver', $$update public.profiles set manager_id = test.v('a2') where id = test.v('e4')$$, 'is a System Administrator');
select test.err('15 A CEO cannot be given an approver', $$update public.profiles set manager_id = test.v('c1') where id = test.v('f1')$$, 'CEO role has no approver');
select test.err('15 A System Administrator cannot be given an approver', $$update public.profiles set manager_id = test.v('b1') where id = test.v('a2')$$, 'System Administrator role has no approver');
select test.noerr('16 Admin deactivates an account', $$update public.profiles set active = false where id = test.v('a3')$$);
select test.err('15 Assignment to an inactive approver is rejected',
  $$update public.profiles set active = false where id = test.v('b2'); update public.profiles set manager_id = test.v('b2') where id = test.v('e4')$$, 'inactive');
select test.noerr('16 Admin reactivates an account', $$update public.profiles set active = true where id = test.v('b2')$$);
select test.noerr('16 Admin deactivates and reactivates an employee', $$update public.profiles set active = false where id = test.v('e2')$$);
select test.noerr('16 ...reactivation', $$update public.profiles set active = true where id = test.v('e2')$$);
select test.ok('16 Activation changes are audited', test.audit10('Account deactivated', '%Ari Admin10%') = 1
  and test.audit10('Account deactivated', '%Eli Emp10%') = 1 and test.audit10('Account activated', '%Eli Emp10%') = 1);
select test.err('Admin cannot change their own role (no self-demotion)', $$update public.profiles set role = 'employee' where id = auth.uid()$$, 'only change your name');
select test.err('Admin cannot deactivate themselves', $$update public.profiles set active = false where id = auth.uid()$$, 'only change your name');
select test.ok('Admin sees the approver impact report', (select count(*) > 0 from public.admin_approver_impact() where approver_id = test.v('b1')));
select test.ok('Admin reads the routing issues report', (select count(*) >= 0 from public.approval_routing_issues()));

-- ===================================================================== 4 INACTIVE ADMIN
reset role; select test.login(test.v('a3')); set role authenticated;
select test.ok('4 An inactive admin is not a member', not public.is_member() and public.me_role() is null);
select test.ok('4 An inactive admin cannot change accounts', test.rows($$update public.profiles set department = 'X' where id = test.v('e4')$$) = 0);
select test.err('4 An inactive admin cannot record account creation', $$select public.admin_record_account_created(test.v('e4'))$$, 'Only the System Administrator');

-- ===================================================================== 17 LAST ACTIVE ADMIN
reset role; select test.logout();
select test.noerr('17 Setup: admin 2 deactivated (primary admin remains)', $$update public.profiles set active = false where id = test.v('a2')$$);
select test.err('17 The last active admin cannot be demoted', $$update public.profiles set role = 'employee' where id = test.v('a1')$$, 'At least one active System Administrator');
select test.err('17 The last active admin cannot be deactivated', $$update public.profiles set active = false where id = test.v('a1')$$, 'At least one active System Administrator');
select test.err('17 The last active admin cannot be deleted', $$delete from auth.users where id = test.v('a1')$$, 'last active System Administrator');
select test.noerr('17 Setup: admin 2 reactivated', $$update public.profiles set active = true where id = test.v('a2')$$);

-- ===================================================================== 5 ACCOUNT CREATION (authorised mechanism)
-- The server action creates the Auth user with the server-only service role, then the
-- signed-in administrator assigns role and approver under RLS and records the creation.
insert into auth.users(id, email, raw_user_meta_data) values (test.v('9d'), 'new@u10.test', '{"full_name":"Nia New10"}');
select test.login(test.v('a1')); set role authenticated;
select test.noerr('5 Admin assigns the new account''s role and approver',
  $$update public.profiles set role = 'pm', manager_id = test.v('b1'), department = 'Ops' where id = test.v('9d')$$);
select test.noerr('5 Admin records the account creation', $$select public.admin_record_account_created(test.v('9d'))$$);
select test.ok('5 Creation is audited and attributed', test.audit10('User account created by System Administrator', '%new@u10.test%Project Manager%') = 1
  and (select actor_id = test.v('a1') from public.audit_logs where action = 'User account created by System Administrator' and detail like '%new@u10.test%'));
select test.err('5 App users cannot insert profiles directly', $$insert into public.profiles(id, email, full_name) values (gen_random_uuid(), 'x@u10.test', 'X')$$, 'permission denied');

-- ===================================================================== 18–20 AUDIT + SETTINGS
select test.ok('18 Admin can read the audit log', (select count(*) > 0 from public.audit_logs));
select test.err('19 Admin cannot edit audit entries', $$update public.audit_logs set detail = 'x'$$, 'permission denied');
select test.err('19 Admin cannot delete audit entries', $$delete from public.audit_logs$$, 'permission denied');
select test.ok('20 Admin updates technical settings',
  test.rows($$update public.org_settings set org_name = 'U10 Co', timesheet_backdate_days = 2 where id$$) = 1);
select test.ok('20 Settings change audited with previous and new values',
  test.audit10('System settings changed', '%organisation name%-> U10 Co%back-dating%-> 2 day%') = 1);
select test.err('Admin does not get HR policy authority', $$select public.save_leave_policies(test.policy_fixture())$$, 'Only HR or the CHRO');
select test.err('Admin cannot add company holidays', $$insert into public.holidays(holiday_date, name) values ('2027-12-24', 'X')$$, 'row-level security');
reset role; select test.logout();
select test.err('19 Even the database operator cannot rewrite audit history', $$update public.audit_logs set detail = 'x' where id = (select max(id) from public.audit_logs)$$, 'permanent');

-- ===================================================================== 22–23 / 32 NO PERSONAL WORKFLOW
select test.login(test.v('a1')); set role authenticated;
select test.err('22 Admin cannot submit personal leave', $$select test.req10('unpaid', test.d10(1), test.d10(1))$$, 'personal leave|row-level security');
select test.err('23 Admin cannot log time', $$select test.log10('09:00', '10:00')$$, 'personal timesheet|row-level security');
select test.err('23 Admin cannot submit a timesheet', $$select public.submit_timesheet_day(null)$$, 'System Administrator role does not have a personal timesheet');
select test.err('Admin cannot request leave cancellation', $$select public.request_leave_cancellation(gen_random_uuid(), 'x')$$, 'System Administrator role does not have personal leave');
reset role; select test.login(test.v('f1')); set role authenticated;
select test.err('32 CEO cannot submit personal leave', $$select test.req10('unpaid', test.d10(1), test.d10(1))$$, 'personal leave|row-level security');
select test.err('32 CEO cannot submit a timesheet', $$select public.submit_timesheet_day(null)$$, 'CEO role does not have a personal timesheet');
reset role; select test.logout();
select test.ok('36 Exempt-role constraints exist',
  (select count(*) from pg_constraint where conname in ('profiles_exempt_no_time_chk', 'profiles_exempt_no_approver_chk')) = 2);
select test.noerr('36 tracks_time is forced off for CEO and Admin', $$update public.profiles set tracks_time = true where id in (test.v('f1'), test.v('a1'))$$);
select test.ok('36 CEO and Admin never track time', (select bool_and(not tracks_time) from public.profiles where role in ('ceo', 'admin')));
select test.ok('36 CEO and Admin are not in the personal workflow',
  not public._has_personal_workflow(test.v('f1')) and not public._has_personal_workflow(test.v('a1')) and public._has_personal_workflow(test.v('e1')));

-- ===================================================================== 24–29 / 33–35 CEO + OTHERS
select test.login(test.v('f1')); set role authenticated;
select test.ok('24 CEO cannot assign roles', test.rows($$update public.profiles set role = 'leader' where id = test.v('e4')$$) = 0);
select test.ok('26 CEO cannot change reporting assignments', test.rows($$update public.profiles set manager_id = test.v('b2') where id = test.v('e4')$$) = 0);
select test.ok('CEO cannot activate / deactivate accounts', test.rows($$update public.profiles set active = false where id = test.v('e4')$$) = 0);
select test.err('25 CEO cannot create accounts', $$select public.admin_record_account_created(test.v('9d'))$$, 'Only the System Administrator');
select test.err('25 CEO cannot insert profiles', $$insert into public.profiles(id, email, full_name) values (gen_random_uuid(), 'y@u10.test', 'Y')$$, 'permission denied');
select test.ok('27 CEO cannot change technical settings', test.rows($$update public.org_settings set org_name = 'CEO Co' where id$$) = 0);
select test.ok('28 CEO cannot read the system audit log', (select count(*) from public.audit_logs) = 0);
select test.err('CEO no longer reads the routing issues report', $$select * from public.approval_routing_issues()$$, 'not allowed');
select test.err('CEO cannot use the admin impact report', $$select * from public.admin_approver_impact()$$, 'not allowed');
select test.noerr('29 CEO keeps the executive organisation overview', $$select public.org_overview(date '2027-01-01', date '2027-01-31')$$);
select test.noerr('29 CEO keeps the leave sync report', $$select public.leave_sync_report()$$);
select test.ok('CEO cannot provision anything', not has_function_privilege('authenticated', 'public.operator_set_role(uuid,public.app_role,uuid,text)', 'execute'));
reset role; select test.login(test.v('9a')); set role authenticated;
select test.ok('33 HR cannot assign roles', test.rows($$update public.profiles set role = 'leader' where id = test.v('e4')$$) = 0);
select test.ok('HR cannot change reporting or account status', test.rows($$update public.profiles set manager_id = null, active = false where id = test.v('e4')$$) = 0);
select test.ok('HR keeps read access to people', (select count(*) > 0 from public.profiles));
select test.noerr('HR keeps leave policy authority', $$select public.save_leave_policies(test.policy_fixture())$$);
select test.ok('HR cannot change technical settings', test.rows($$update public.org_settings set org_name = 'HR Co' where id$$) = 0);
reset role; select test.login(test.v('c1')); set role authenticated;
select test.ok('34 CHRO cannot assign roles', test.rows($$update public.profiles set role = 'leader' where id = test.v('e4')$$) = 0);
select test.ok('CHRO cannot change technical settings', test.rows($$update public.org_settings set timesheet_backdate_days = 5 where id$$) = 0);
select test.ok('CHRO cannot read the system audit log', (select count(*) from public.audit_logs) = 0);
reset role; select test.login(test.v('e1')); set role authenticated;
select test.err('35 An employee cannot promote themselves', $$update public.profiles set role = 'admin' where id = auth.uid()$$, 'only change your name');
select test.err('35 ...nor clear their approver', $$update public.profiles set manager_id = null where id = auth.uid()$$, 'only change your name');
select test.noerr('Employees can still change their own name', $$update public.profiles set full_name = 'Eve Emp10' where id = auth.uid()$$);
reset role; select test.logout();
-- policies restored after the HR save above
update public.leave_policies set days_per_year = 5 where type = 'casual';

-- ===================================================================== 37–44 HIERARCHY REGRESSION
select test.login(test.v('e1')); set role authenticated;
select test.noerr('37 Employee submits leave', $$select test.req10('unpaid', test.d10(0), test.d10(0))$$);
select test.ok('37 Employee leave -> Manager', (test.lrow(test.lv10(test.v('e1'), test.d10(0)))).approval_route = 'manager');
select test.noerr('37 Employee logs and submits a timesheet', $$select test.log10('09:00', '10:00'), public.submit_timesheet_day(null)$$);
select test.ok('37 Employee timesheet -> Manager', test.sheet10(test.v('e1')) = 'manager');
reset role; select test.login(test.v('d1')); set role authenticated;
select test.noerr('38 Team Leader submits leave + timesheet', $$select test.req10('unpaid', test.d10(0), test.d10(0)), test.log10('09:00', '10:00'), public.submit_timesheet_day(null)$$);
select test.ok('38 Team Leader -> Manager', (test.lrow(test.lv10(test.v('d1'), test.d10(0)))).approval_route = 'manager' and test.sheet10(test.v('d1')) = 'manager');
reset role; select test.login(test.v('9b')); set role authenticated;
select test.noerr('39 PM submits leave + timesheet', $$select test.req10('unpaid', test.d10(0), test.d10(0)), test.log10('09:00', '10:00'), public.submit_timesheet_day(null)$$);
select test.ok('39 PM -> Manager', (test.lrow(test.lv10(test.v('9b'), test.d10(0)))).approval_route = 'manager' and test.sheet10(test.v('9b')) = 'manager');
reset role; select test.login(test.v('b1')); set role authenticated;
select test.noerr('40 Manager submits leave + timesheet', $$select test.req10('unpaid', test.d10(0), test.d10(0)), test.log10('09:00', '10:00'), public.submit_timesheet_day(null)$$);
select test.ok('40 Manager -> CHRO', (test.lrow(test.lv10(test.v('b1'), test.d10(0)))).approval_route = 'chro' and test.sheet10(test.v('b1')) = 'chro');
select test.noerr('37 Assigned Manager approves the employee', $$select public.decide_leave(test.lv10(test.v('e1'), test.d10(0)), 'approved')$$);
reset role; select test.login(test.v('9a')); set role authenticated;
select test.noerr('41 HR submits leave + timesheet', $$select test.req10('unpaid', test.d10(0), test.d10(0)), test.log10('09:00', '10:00'), public.submit_timesheet_day(null)$$);
select test.ok('41 HR -> CHRO', (test.lrow(test.lv10(test.v('9a'), test.d10(0)))).approval_route = 'chro' and test.sheet10(test.v('9a')) = 'chro');
select test.err('HR cannot approve anything', $$select public.decide_leave(test.lv10(test.v('d1'), test.d10(0)), 'approved')$$, 'assigned Manager');
reset role; select test.login(test.v('c1')); set role authenticated;
select test.noerr('42 CHRO submits leave + timesheet', $$select test.req10('unpaid', test.d10(0), test.d10(0)), test.log10('09:00', '10:00'), public.submit_timesheet_day(null)$$);
select test.ok('42 CHRO -> CEO', (test.lrow(test.lv10(test.v('c1'), test.d10(0)))).approval_route = 'ceo' and test.sheet10(test.v('c1')) = 'ceo');
select test.err('43 CHRO cannot approve their own leave', $$select public.decide_leave(test.lv10(test.v('c1'), test.d10(0)), 'approved')$$, 'your own');
select test.noerr('40 Assigned CHRO approves the Manager', $$select public.decide_leave(test.lv10(test.v('b1'), test.d10(0)), 'approved')$$);
reset role; select test.login(test.v('f1')); set role authenticated;
select test.err('31 CEO cannot approve a Manager', $$select public.decide_leave(test.lv10(test.v('9a'), test.d10(0)), 'approved')$$, 'assigned CHRO');
select test.noerr('30 CEO approves the assigned CHRO''s leave', $$select public.decide_leave(test.lv10(test.v('c1'), test.d10(0)), 'approved')$$);
select test.noerr('30 CEO approves the assigned CHRO''s timesheet', $$select public.decide_timesheet_day(test.v('c1'), public.org_today(), 'approved')$$);
reset role; select test.login(test.v('b2')); set role authenticated;
select test.err('44 An unassigned Manager cannot decide', $$select public.decide_leave(test.lv10(test.v('d1'), test.d10(0)), 'approved')$$, 'assigned Manager');
reset role; select test.login(test.v('a1')); set role authenticated;
select test.err('21 Admin cannot approve leave', $$select public.decide_leave(test.lv10(test.v('d1'), test.d10(0)), 'approved')$$, 'assigned Manager');
select test.err('21 Admin cannot approve timesheets', $$select public.decide_timesheet_day(test.v('d1'), public.org_today(), 'approved')$$, 'assigned Manager');
select test.ok('21 Admin has nothing to approve', (select leave_pending + timesheet_pending + cancellation_pending + conflict_pending = 0 from public.approval_counts()));

-- 45/46 reassignment while pending
select test.noerr('45 Admin reassigns the Team Leader from Manager to Manager 2', $$update public.profiles set manager_id = test.v('b2') where id = test.v('d1')$$);
reset role; select test.login(test.v('b1')); set role authenticated;
select test.err('45 The former approver loses authority at once', $$select public.decide_leave(test.lv10(test.v('d1'), test.d10(0)), 'approved')$$, 'assigned Manager');
reset role; select test.login(test.v('b2')); set role authenticated;
select test.ok('46 The new approver''s counter includes the request', (select leave_pending >= 1 and timesheet_pending >= 1 from public.approval_counts()));
select test.ok('46 The new approver was notified', test.notif10(test.v('b2'), '%Lia Lead10%now await your approval%') >= 1);
select test.noerr('45 The new approver decides', $$select public.decide_leave(test.lv10(test.v('d1'), test.d10(0)), 'approved')$$);

-- 47/48/72 cancellation + conflicts follow the hierarchy
reset role; select test.login(test.v('e1')); set role authenticated;
select test.noerr('47 Employee requests cancellation of approved leave',
  $$select public.request_leave_cancellation(test.lv10(test.v('e1'), test.d10(0)), 'Plans changed')$$);
reset role; select test.login(test.v('b2')); set role authenticated;
select test.err('47 Another Manager cannot decide the cancellation',
  $$select public.decide_leave_cancellation((select id from public.leave_cancellation_requests where requested_by = test.v('e1') and status = 'pending'), 'approved')$$, 'assigned Manager|not found');
select test.ok('48 Conflict authority follows the hierarchy (not assigned)', not public.can_decide_leave(test.v('e1')));
reset role; select test.login(test.v('b1')); set role authenticated;
select test.ok('48 Conflict authority follows the hierarchy (assigned)', public.can_decide_leave(test.v('e1')));
select test.noerr('72 Assigned Manager approves the cancellation',
  $$select public.decide_leave_cancellation((select id from public.leave_cancellation_requests where requested_by = test.v('e1') and status = 'pending'), 'approved')$$);
select test.ok('72 Approved leave cancelled (record kept)', (test.lrow(test.lv10(test.v('e1'), test.d10(0)))).status = 'cancelled');
reset role; select test.login(test.v('e1')); set role authenticated;
select test.ok('73 Timesheet 30-minute window unchanged (still editable after submitting)', public.timesheet_day_editable(auth.uid(), public.org_today()));

-- ===================================================================== 49–68 PENDING LEAVE EDITING
select test.noerr('49 Employee submits casual leave (1 day)', $$select test.req10('casual', test.d10(2), test.d10(2))$$);
reset role;
create temporary table t_orig on commit preserve rows as select * from public.leave_requests where id = test.lv10(test.v('e1'), test.d10(2));
grant select on t_orig to authenticated;
select test.login(test.v('e1')); set role authenticated;
select test.ok('49 The deadline is 30 minutes after submission (set by the database)',
  (select edit_until = last_submitted_at + interval '30 minutes' from t_orig));
select test.ok('49 The request is editable straight away', public.leave_request_editable((select id from t_orig)));
select test.ok('49/50 Pending leave can be edited inside the window (3 days, new reason)',
  test.rows($$update public.leave_requests set end_date = test.d10(2) + 2, reason = 'Updated private reason' where id = (select id from t_orig)$$) = 1);
select test.ok('55 The request stays pending', (test.lrow((select id from t_orig))).status = 'pending');
select test.ok('52 submitted_at unchanged', (test.lrow((select id from t_orig))).submitted_at = (select submitted_at from t_orig));
select test.ok('53 last_submitted_at unchanged', (test.lrow((select id from t_orig))).last_submitted_at = (select last_submitted_at from t_orig));
select test.ok('54 The deadline is not extended', (test.lrow((select id from t_orig))).edit_until = (select edit_until from t_orig));
select test.ok('65 Working days recalculated (3)', (test.lrow((select id from t_orig))).days = 3);
select test.ok('65 Balance reflects the edit (3 pending, no double reservation)',
  (select pending = 3 from public.leave_balance(auth.uid(), 2027) where type = 'casual'));
select test.err('65 An edit beyond the balance is refused', $$update public.leave_requests set end_date = test.d10(3) + 2 where id = (select id from t_orig)$$, 'Not enough casual leave');
select test.err('56 Pending leave cannot be turned back into a draft', $$update public.leave_requests set status = 'draft' where id = (select id from t_orig)$$, 'cannot be turned back into a draft');
select test.err('63 Forged deadline is refused', $$update public.leave_requests set edit_until = now() + interval '1 day' where id = (select id from t_orig)$$, 'permission denied');
select test.err('63 Forged submission time is refused', $$update public.leave_requests set last_submitted_at = now() where id = (select id from t_orig)$$, 'permission denied');
select test.err('Edited reason cannot be empty', $$update public.leave_requests set reason = '  ' where id = (select id from t_orig)$$, 'enter a reason');
select test.ok('68 Edit recorded in the leave history', (select count(*) = 1 from public.leave_history where leave_id = (select id from t_orig) and action = 'Edited'));
reset role;
select test.ok('68 Assigned approver notified of the update', test.notif10(test.v('b1'), 'Eve Emp10 (Employee) updated their pending leave request%') = 1);
select test.ok('68 Unrelated approvers not notified', test.notif10(test.v('b2'), '%updated their pending leave%') = 0 and test.notif10(test.v('c1'), '%updated their pending leave%') = 0);
select test.ok('68 Edit audited without the confidential reason text',
  test.audit10('Leave request edited', '%Eve Emp10%reason updated%') = 1
  and not exists (select 1 from public.audit_logs where detail like '%private reason%' or detail like '%Private reason%'));
select test.ok('68 Same request id, no duplicate', (select count(*) from public.leave_requests where user_id = test.v('e1') and start_date = test.d10(2)) = 1);

-- 62 another user
select test.login(test.v('e2')); set role authenticated;
select test.ok('62 Another user cannot edit the request', test.rows($$update public.leave_requests set reason = 'hijack' where id = (select id from t_orig)$$) = 0);
reset role; select test.login(test.v('e2'));
select test.err('62 ...even bypassing RLS, the trigger refuses', $$update public.leave_requests set reason = 'hijack' where id = (select id from t_orig)$$, 'Only the requester');

-- 67 stale approval: approver opened the old version
reset role;
create temporary table t_seen on commit preserve rows as select test.expected((select id from t_orig)) as e;
grant select on t_seen to authenticated;
select test.login(test.v('e1')); set role authenticated;
select test.noerr('67 Employee edits after the approver opened the request', $$update public.leave_requests set half = 'AM', end_date = start_date where id = (select id from t_orig)$$);
select test.ok('66 Full day -> half day recalculates to 0.5', (test.lrow((select id from t_orig))).days = 0.5);
reset role; select test.login(test.v('b1')); set role authenticated;
select test.err('67 A stale decision is refused', $$select public.decide_leave((select id from t_orig), 'approved', '', (select e from t_seen))$$, 'edited by the requester');

-- 66 half-day overlap revalidation
reset role; select test.login(test.v('e1')); set role authenticated;
select test.noerr('66 A PM half-day on the same date does not overlap the AM half-day', $$select test.req10('casual', test.d10(2), test.d10(2), 'PM')$$);
select test.err('66 Editing PM -> AM revalidates the overlap', $$update public.leave_requests set half = 'AM' where id = (select id from public.leave_requests where user_id = auth.uid() and start_date = test.d10(2) and half = 'PM')$$, 'overlaps');
select test.err('66 Editing PM -> full day revalidates the overlap', $$update public.leave_requests set half = 'none' where id = (select id from public.leave_requests where user_id = auth.uid() and start_date = test.d10(2) and half = 'PM')$$, 'overlaps');

-- 57 approved within the original window
reset role; select test.login(test.v('b1')); set role authenticated;
select test.noerr('67 The decision with the current details succeeds', $$select public.decide_leave((select id from t_orig), 'approved', '', test.expected((select id from t_orig)))$$);
reset role; select test.login(test.v('e1')); set role authenticated;
select test.ok('57 Approved leave cannot be edited inside the original window', test.rows($$update public.leave_requests set reason = 'later' where id = (select id from t_orig)$$) = 0);
select test.ok('57 ...and is reported as not editable', not public.leave_request_editable((select id from t_orig)));
reset role; select test.login(test.v('e1'));
select test.err('57 ...even bypassing RLS', $$update public.leave_requests set reason = 'later' where id = (select id from t_orig)$$, 'editing window');

-- 58 rejected
reset role; select test.login(test.v('e1')); set role authenticated;
select test.noerr('58 Employee submits another request', $$select test.req10('unpaid', test.d10(4), test.d10(4))$$);
reset role; select test.login(test.v('b1')); set role authenticated;
select test.noerr('58 Manager rejects it', $$select public.decide_leave(test.lv10(test.v('e1'), test.d10(4)), 'rejected', 'No')$$);
reset role; select test.login(test.v('e1')); set role authenticated;
select test.ok('58 Rejected leave cannot be edited inside the window', test.rows($$update public.leave_requests set reason = 'x' where id = test.lv10(test.v('e1'), test.d10(4))$$) = 0);

-- 59 cancelled / 71 cancellation
select test.noerr('71 Employee submits a pending request', $$select test.req10('unpaid', test.d10(5), test.d10(5))$$);
select test.noerr('71 ...and cancels it', $$select public.cancel_leave(test.lv10(test.v('e1'), test.d10(5)))$$);
select test.ok('59 Cancelled leave cannot be edited', test.rows($$update public.leave_requests set reason = 'x' where id = test.lv10(test.v('e1'), test.d10(5))$$) = 0);
select test.ok('71 The cancelled record and its history are kept',
  (test.lrow(test.lv10(test.v('e1'), test.d10(5)))).status = 'cancelled'
  and (select count(*) >= 2 from public.leave_history where leave_id = test.lv10(test.v('e1'), test.d10(5))));

-- 51 / 64 deadline
select test.noerr('51 Employee submits a request', $$select test.req10('unpaid', test.d10(6), test.d10(6))$$);
reset role; select test.set_deadline(test.lv10(test.v('e1'), test.d10(6)), clock_timestamp());
select test.login(test.v('e1')); set role authenticated;
select test.ok('51 At exactly the deadline editing is refused', test.rows($$update public.leave_requests set reason = 'late' where id = test.lv10(test.v('e1'), test.d10(6))$$) = 0);
reset role; select test.set_deadline(test.lv10(test.v('e1'), test.d10(6)), clock_timestamp() - interval '1 minute');
select test.login(test.v('e1')); set role authenticated;
select test.ok('64 A direct API edit after expiry changes nothing', test.rows($$update public.leave_requests set reason = 'late' where id = test.lv10(test.v('e1'), test.d10(6))$$) = 0);
select test.ok('64 Not editable after expiry', not public.leave_request_editable(test.lv10(test.v('e1'), test.d10(6))));
reset role; select test.login(test.v('e1'));
select test.err('64 ...and the trigger refuses even without RLS', $$update public.leave_requests set reason = 'late' where id = test.lv10(test.v('e1'), test.d10(6))$$, 'editing window');
reset role; select test.login(test.v('e1')); set role authenticated;
select test.noerr('Expired pending leave can still be cancelled', $$select public.cancel_leave(test.lv10(test.v('e1'), test.d10(6)))$$);

-- 60 / 61 changes requested + genuine resubmission
select test.noerr('60 Employee submits a request', $$select test.req10('unpaid', test.d10(7), test.d10(7))$$);
reset role; select test.set_deadline(test.lv10(test.v('e1'), test.d10(7)), clock_timestamp() - interval '1 minute');
create temporary table t_c on commit preserve rows as select * from public.leave_requests where id = test.lv10(test.v('e1'), test.d10(7));
grant select on t_c to authenticated;
select test.login(test.v('b1')); set role authenticated;
select test.noerr('60 Manager requests changes', $$select public.decide_leave((select id from t_c), 'changes', 'Fix the dates')$$);
reset role; select test.login(test.v('e1')); set role authenticated;
select test.noerr('60 Changes-requested leave can still be corrected (as a draft)', $$update public.leave_requests set end_date = test.d10(7) + 1, status = 'draft' where id = (select id from t_c)$$);
select test.noerr('61 Genuine resubmission works', $$update public.leave_requests set status = 'pending' where id = (select id from t_c)$$);
select test.ok('61 Resubmission opens a new 30-minute window',
  (select l.last_submitted_at > c.last_submitted_at and l.edit_until = l.last_submitted_at + interval '30 minutes' and l.submitted_at = c.submitted_at
   from t_c c, test.lrow(c.id) l));
select test.ok('61 The resubmitted request is editable again', public.leave_request_editable((select id from t_c)));

-- 69/70 no deletion
select test.noerr('70 Setup: a never-submitted draft', $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status) values (auth.uid(), 'unpaid', test.d10(8), test.d10(8), '', 'draft')$$);
select test.err('70 Direct deletion of a draft is refused', $$delete from public.leave_requests where id = test.lv10(test.v('e1'), test.d10(8))$$, 'permission denied');
select test.err('70 Direct deletion of submitted leave is refused', $$delete from public.leave_requests where id = (select id from t_orig)$$, 'permission denied');
select test.noerr('71 Abandoned drafts are cancelled instead (non-destructive)', $$select public.cancel_leave(test.lv10(test.v('e1'), test.d10(8)))$$);
reset role; select test.login(test.v('a1')); set role authenticated;
select test.err('70 The System Administrator cannot delete leave either', $$delete from public.leave_requests$$, 'permission denied');
reset role; select test.logout();
select test.err('70 Even a database operator delete is refused by the trigger', $$delete from public.leave_requests where id = (select id from t_orig)$$, 'permanent records');
select test.ok('70 No delete policy on leave_requests', not exists (select 1 from pg_policies where tablename = 'leave_requests' and cmd = 'DELETE'));

-- ===================================================================== EXEMPT-ROLE CONVERSION
select test.login(test.v('e4')); set role authenticated;
select test.noerr('Setup: employee with a pending request', $$select test.req10('unpaid', test.d10(9), test.d10(9))$$);
reset role; select test.login(test.v('a1')); set role authenticated;
select test.err('Converting someone with unresolved requests to CEO is blocked', $$update public.profiles set role = 'ceo', manager_id = null where id = test.v('e4')$$, 'unresolved personal requests');
select test.err('...and to System Administrator', $$update public.profiles set role = 'admin', manager_id = null where id = test.v('e4')$$, 'unresolved personal requests');
reset role; select test.login(test.v('e4')); set role authenticated;
select test.noerr('The requester cancels it', $$select public.cancel_leave(test.lv10(test.v('e4'), test.d10(9)))$$);
reset role; select test.login(test.v('a1')); set role authenticated;
select test.noerr('Now the conversion is allowed', $$update public.profiles set role = 'admin', manager_id = null where id = test.v('e4')$$);
reset role;
select test.ok('Historical leave of the converted account is preserved', (select count(*) from public.leave_requests where user_id = test.v('e4')) = 1);
select test.login(test.v('a1')); set role authenticated;
select test.noerr('Back to Employee (with a Manager)', $$update public.profiles set role = 'employee', manager_id = test.v('b1') where id = test.v('e4')$$);

-- ===================================================================== SECURITY DEFINER hygiene
reset role; select test.logout();
select test.ok('Every new SECURITY DEFINER function pins search_path',
  not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.prosecdef
                and p.proname in ('is_active_admin', '_has_personal_workflow', 'leave_request_editable', 'admin_record_account_created',
                                  'admin_approver_impact', 'operator_allow_signup', 'admin_provisioning_preflight', 'operator_provision_admin',
                                  'decide_leave', 'leave_before_write', 'leave_after_write', 'guard_profile_update', 'profiles_validate_hierarchy',
                                  'handle_new_user', 'audit_row_change', 'approval_routing_issues')
                and not exists (select 1 from unnest(p.proconfig) c where c like 'search_path=%')));
select test.ok('Operator functions are not executable by app users',
  not has_function_privilege('authenticated', 'public.operator_provision_admin(text,text,boolean,text)', 'execute')
  and not has_function_privilege('authenticated', 'public.operator_allow_signup(text,text,interval)', 'execute')
  and not has_function_privilege('authenticated', 'public.admin_provisioning_preflight(text)', 'execute')
  and not has_function_privilege('anon', 'public.decide_leave(uuid,text,text,jsonb)', 'execute')
  and not has_function_privilege('anon', 'public.leave_request_editable(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.admin_record_account_created(uuid,text)', 'execute')
  and not has_function_privilege('anon', 'public.is_active_admin()', 'execute'));
select test.ok('Operator functions are available to the server-side service role',
  has_function_privilege('service_role', 'public.operator_provision_admin(text,text,boolean,text)', 'execute'));

reset role;
\o
\echo ===== UPDATE 0010 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more update 0010 tests failed.';
  end if;
end $$;
