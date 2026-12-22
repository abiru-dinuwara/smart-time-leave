-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0012 — in-app account creation, database side.
-- Replays, step by step, what People Management → Create account does after
-- 0012, on the populated upgrade database:
--   (a) Supabase Auth inserts the auth.users row (here: the trusted operator,
--       as GoTrue does with its own database role);
--   (b) the existing trigger creates the profile as an Employee;
--   (c) the System Administrator's OWN session sets role, approver, details,
--       time tracking and status (RLS + hierarchy validation + audit);
--   (d) admin_record_account_created() writes the audit entry;
--   (e) compensation = deleting only the new auth user removes its profile.
-- Allowed sign-up domain in this fixture: u10.test.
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
create or replace function test.n(p text) returns uuid language sql immutable as $$
  select ('12000000-0000-0000-0000-0000000000' || p)::uuid
$$;
create temp table t95 (k text primary key, v text);
grant all on t95 to authenticated;
insert into t95 select 'others', md5(string_agg(id::text || role::text || coalesce(manager_id::text, '') || active::text, ',' order by id)) from public.profiles;

-- ---------------------------------------------------------------- (a)+(b) sign-up creates an Employee profile
insert into auth.users(id, email, raw_user_meta_data) values
  (test.n('01'), 'new.employee@u10.test', '{"full_name":"New Employee"}'),
  (test.n('02'), 'new.pm@u10.test',       '{"full_name":"New PM"}'),
  (test.n('03'), 'new.hr@u10.test',       '{"full_name":"New HR"}'),
  (test.n('04'), 'new.inactive@u10.test', '{"full_name":"New Inactive"}'),
  (test.n('05'), 'new.noappr@u10.test',   '{"full_name":"New NoApprover", "role":"admin"}'),
  (test.n('06'), 'new.bad@u10.test',      '{"full_name":"New Bad"}');
select test.ok('PROV-1 The trigger creates exactly one profile per new sign-in',
  (select count(*) from public.profiles where id in (test.n('01'), test.n('02'), test.n('03'), test.n('04'), test.n('05'), test.n('06'))) = 6);
select test.ok('PROV-1 New profiles start as Employee, active, no approver (no elevated privilege)',
  not exists (select 1 from public.profiles where id in (test.n('01'), test.n('02'), test.n('03'), test.n('04'), test.n('05'), test.n('06'))
              and (role <> 'employee' or manager_id is not null or not active)));
select test.ok('SEC Sign-up metadata cannot set a role (role "admin" in metadata ignored)', (select role from public.profiles where id = test.n('05')) = 'employee');
select test.err('PROV-2 A sign-up outside the allowed email domain is refused by the database (app shows "database refused")',
  $$insert into auth.users(id, email, raw_user_meta_data) values (test.n('09'), 'outsider@elsewhere.test', '{}')$$, 'Sign-ups are limited');
select test.err('PROV-2 A second sign-in with the same email (any case) cannot get a second profile',
  $$insert into public.profiles(id, email, full_name) values (gen_random_uuid(), 'NEW.EMPLOYEE@u10.test', 'Dup')$$, 'duplicate key|unique');

-- ---------------------------------------------------------------- duplicate detection used by the app
select test.login(test.v('a1')); set role authenticated;
select test.ok('PROV-3 admin_email_in_use finds an existing email, case-insensitive', public.admin_email_in_use('  New.Employee@U10.test '));
select test.ok('PROV-3 admin_email_in_use is false for an unused email', not public.admin_email_in_use('nobody.yet@u10.test'));
reset role;
select test.login(test.v('9a')); set role authenticated;
select test.err('SEC HR cannot use the admin email check', $$select public.admin_email_in_use('x@u10.test')$$, 'Not allowed');
reset role;

-- ---------------------------------------------------------------- (c) the administrator configures the new accounts
select test.login(test.v('a1')); set role authenticated;
select test.noerr('PROV-4 Admin configures an Employee: approver = Manager, tracks time, active',
  $$update public.profiles set role = 'employee', manager_id = test.v('b1'), tracks_time = true, active = true,
      emp_no = 'E-9001', department = 'Engineering' where id = test.n('01')$$);
select test.noerr('PROV-4 Admin configures a Project Manager (approver = Manager)',
  $$update public.profiles set role = 'pm', manager_id = test.v('b1'), tracks_time = true where id = test.n('02')$$);
select test.noerr('PROV-4 Admin configures an HR account (approver = CHRO)',
  $$update public.profiles set role = 'hr', manager_id = test.v('c1'), tracks_time = false where id = test.n('03')$$);
select test.noerr('PROV-5 Admin creates an account as INACTIVE (status chosen at creation)',
  $$update public.profiles set active = false, manager_id = test.v('b1'), tracks_time = true where id = test.n('04')$$);
select test.noerr('PROV-6 POL-02 preserved: an active account without an approver is allowed',
  $$update public.profiles set tracks_time = true where id = test.n('05')$$);
select test.err('PROV-7 An approver with the wrong role is refused (Employee -> HR as approver)',
  $$update public.profiles set manager_id = test.v('9a') where id = test.n('06')$$, 'approver|must');
select test.err('PROV-7 A non-existent approver is refused',
  $$update public.profiles set manager_id = gen_random_uuid() where id = test.n('06')$$, 'does not exist|approver|foreign key');
select test.ok('PROV-7 The refused configuration left the account unchanged', (select manager_id is null from public.profiles where id = test.n('06')));
-- (d) audit
select test.noerr('PROV-8 Admin records the creation in the audit log', $$select public.admin_record_account_created(test.n('01'), 'created in the app by test')$$);
reset role; select test.logout();

select test.ok('PROV-4 Saved configuration matches what was requested (the app reads it back)',
  (select role = 'employee' and manager_id = test.v('b1') and tracks_time and active and emp_no = 'E-9001' from public.profiles where id = test.n('01'))
  and (select role = 'pm' from public.profiles where id = test.n('02'))
  and (select role = 'hr' and manager_id = test.v('c1') and not tracks_time from public.profiles where id = test.n('03'))
  and (select not active from public.profiles where id = test.n('04')));
select test.ok('PROV-8 Audit: account created (trigger), role change, approver change, admin creation entry',
  exists (select 1 from public.audit_logs where action = 'User account created' and detail like 'New Employee%')
  and exists (select 1 from public.audit_logs where action = 'Role changed' and detail like 'New PM%')
  and exists (select 1 from public.audit_logs where action = 'Reporting approver changed' and detail like 'New Employee%')
  and exists (select 1 from public.audit_logs where action = 'User account created by System Administrator' and detail like 'New Employee%' and actor_id = test.v('a1')));

-- ---------------------------------------------------------------- unauthorised roles cannot provision
select test.login(test.v('9a')); set role authenticated;
select test.noerr('SEC HR cannot configure a new account (0 rows)', $$update public.profiles set role = 'manager' where id = test.n('06')$$);
select test.err('SEC HR cannot write the account-created audit entry', $$select public.admin_record_account_created(test.n('06'))$$, 'Only the System Administrator');
reset role; select test.login(test.v('c1')); set role authenticated;
select test.noerr('SEC CHRO cannot configure a new account (0 rows)', $$update public.profiles set role = 'manager' where id = test.n('06')$$);
reset role; select test.login(test.v('f1')); set role authenticated;
select test.noerr('SEC CEO cannot configure a new account (0 rows)', $$update public.profiles set role = 'admin' where id = test.n('06')$$);
reset role; select test.login(test.w('a7')); set role authenticated;
select test.noerr('SEC Project Manager cannot configure a new account (0 rows)', $$update public.profiles set role = 'admin' where id = test.n('06')$$);
reset role; select test.login(test.n('06')); set role authenticated;
select test.err('SEC The new user cannot raise their own role', $$update public.profiles set role = 'admin' where id = auth.uid()$$, 'only change your name');
reset role; select test.login(test.v('a3')); set role authenticated;
select test.ok('SEC An INACTIVE System Administrator is not an active admin', not public.is_active_admin());
select test.err('SEC An inactive System Administrator cannot use the admin email check', $$select public.admin_email_in_use('x@u10.test')$$, 'Not allowed');
reset role; select test.logout();
select test.ok('SEC Account 06 is still an unconfigured Employee after all refused attempts', (select role = 'employee' and manager_id is null from public.profiles where id = test.n('06')));

-- ---------------------------------------------------------------- the new users work with the right permissions
select test.login(test.n('01')); set role authenticated;
select test.ok('PROV-9 New Employee is an active member and reads their own profile', public.is_member() and exists (select 1 from public.profiles where id = auth.uid() and role = 'employee'));
select test.noerr('PROV-9 New Employee with an approver can submit leave',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status) values (auth.uid(), 'annual', date '2027-04-05', date '2027-04-05', 'First leave', 'pending')$$);
select test.ok('PROV-9 New Employee cannot read the audit log or other people''s leave',
  (select count(*) from public.audit_logs) = 0 and not exists (select 1 from public.leave_requests where user_id <> auth.uid()));
reset role; select test.login(test.n('02')); set role authenticated;
select test.noerr('PROV-9 New Project Manager can create a project',
  $$insert into public.projects(code, name, pm_id) values ('NEWPM1', 'New PM project', auth.uid()) returning id$$);
reset role; select test.login(test.n('04')); set role authenticated;
select test.ok('PROV-9 Inactive new account is not an app member (cannot use the app)', not public.is_member());
reset role; select test.login(test.n('05')); set role authenticated;
select test.err('PROV-9 Active account without approver: submission blocked with an explanation (POL-02)',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status) values (auth.uid(), 'annual', date '2027-04-05', date '2027-04-05', 'No approver', 'pending')$$, 'do not have an assigned');
reset role; select test.logout();
select test.login(test.v('b1')); set role authenticated;
select test.ok('PROV-9 The assigned Manager sees the new Employee''s request (approval workflow intact)',
  exists (select 1 from public.leave_requests where user_id = test.n('01') and status = 'pending'));
reset role; select test.logout();

-- ---------------------------------------------------------------- (e) compensation removes only the new account
delete from auth.users where id = test.n('06');   -- what auth.admin.deleteUser(uid) does for the just-created user
select test.ok('PROV-10 Removing the just-created sign-in removes its profile (no orphan)', not exists (select 1 from public.profiles where id = test.n('06')));
select test.ok('PROV-10 Existing accounts were not changed by any of this',
  (select md5(string_agg(id::text || role::text || coalesce(manager_id::text, '') || active::text, ',' order by id)) from public.profiles
    where id not in (test.n('01'), test.n('02'), test.n('03'), test.n('04'), test.n('05'))) = (select v from t95 where k = 'others'));

\o
\echo ===== ACCOUNT PROVISIONING (0012) RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more account provisioning tests failed.';
  end if;
end $$;
