-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0025: anonymous access to database functions is closed (QA finding H1).
-- Covers: no function open to PUBLIC or anon except calendar_feed; the global PUBLIC default is
-- switched off for new functions; the routing-issues report refuses an anonymous or unsigned web
-- call but still serves a signed-in HR/Admin and a trusted database session; every function the
-- app calls as a signed-in user is still executable by signed-in users; service_role keeps its
-- grants. Accounts use the prefix 2500…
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
  select ('25000000-0000-0000-0000-0000000000' || p)::uuid $$;
grant usage on schema test to authenticated, service_role;
grant execute on function test.c(text) to authenticated, service_role;

create temp table u25_org as select allowed_email_domain from public.org_settings where id;
update public.org_settings set allowed_email_domain = null where id;
insert into auth.users(id, email, raw_user_meta_data) values
 (test.c('b1'), 'hr@u25.test',  '{"full_name":"U25 HR"}'),
 (test.c('e1'), 'emp@u25.test', '{"full_name":"U25 Employee"}')
on conflict (id) do nothing;
select public.operator_set_role(test.c('b1'), 'hr', null, 'u25');
select public.operator_set_role(test.c('e1'), 'employee', null, 'u25');
update public.profiles set active = true where id::text like '25000000-%';
update public.org_settings o set allowed_email_domain = s.allowed_email_domain from u25_org s where o.id;

-- ---------- 1. what is open to the public, from the catalogue ----------
select test.ok('No function we own is executable by PUBLIC (triggers included)',
  not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.proowner = (select oid from pg_roles where rolname = current_user)
                and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')
                and exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0)));
select test.ok('The only function anon can execute is calendar_feed(text)',
  (select coalesce(array_agg(p.proname::text order by p.proname), '{}') from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and has_function_privilege('anon', p.oid, 'execute')
      and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e'))
  = array['calendar_feed']);
select test.ok('A function created from now on is private by default',
  (select coalesce((select false from pg_default_acl d where d.defaclobjtype = 'f' and d.defaclnamespace = 0
                    and exists (select 1 from aclexplode(d.defaclacl) a where a.grantee = 0)), true)));
create function public.u25_probe() returns int language sql as $$ select 1 $$;
select test.ok('A newly created function is not executable by anon or authenticated until granted',
  not has_function_privilege('anon', 'public.u25_probe()', 'execute')
  and not has_function_privilege('authenticated', 'public.u25_probe()', 'execute'));
drop function public.u25_probe();

-- ---------- 2. the leak itself, as the web API sees it ----------
-- (the recording helpers need to be usable by anon for this section only; revoked again below)
grant usage on schema test to anon;
grant execute on all functions in schema test to anon;
grant insert, select on test.results to anon;
grant usage on sequence test.results_n_seq to anon;
set role anon;
select test.err('Anonymous caller cannot run approval_routing_issues()', $$select * from public.approval_routing_issues()$$, 'permission denied');
select test.err('Anonymous caller cannot run org_overview()', $$select * from public.org_overview(current_date, current_date)$$, 'permission denied');
select test.err('Anonymous caller cannot run approval_counts()', $$select * from public.approval_counts()$$, 'permission denied');
select test.err('Anonymous caller cannot run leave_sync_report()', $$select * from public.leave_sync_report()$$, 'permission denied');
select test.err('Anonymous caller cannot run team_availability()', $$select * from public.team_availability(current_date)$$, 'permission denied');
select test.noerr('Anonymous caller can still open the calendar feed (returns nothing without a valid token)', $$select * from public.calendar_feed('0000000000000000000000000000000000000000000000000000000000000000')$$);
reset role;
revoke insert, select on test.results from anon;
revoke usage on sequence test.results_n_seq from anon;
revoke execute on all functions in schema test from anon;
revoke usage on schema test from anon;

-- ---------- 3. the function's own guard (defence in depth) ----------
-- A web API session connects as a login role such as "authenticator" and then switches role;
-- session_user stays the login role. u25_api stands in for it.
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'u25_api') then create role u25_api nologin; end if;
end $$;
grant authenticated, anon to u25_api;
grant usage on schema test to u25_api;
grant execute on all functions in schema test to u25_api;
grant insert, select on test.results to u25_api;
grant usage on sequence test.results_n_seq to u25_api;
select test.logout();

set session authorization u25_api;
set role authenticated;
select test.err('A web session with no sign-in is refused even when the function is executable', $$select * from public.approval_routing_issues()$$, 'not allowed');
reset role;
reset session authorization;

select test.login(test.c('e1'));
set session authorization u25_api;
set role authenticated;
select test.err('A signed-in employee is refused', $$select * from public.approval_routing_issues()$$, 'not allowed');
reset role;
reset session authorization;

select test.login(test.c('b1'));
set session authorization u25_api;
set role authenticated;
select test.noerr('A signed-in HR user can read the routing report', $$select * from public.approval_routing_issues()$$);
reset role;
reset session authorization;
select test.logout();

select test.ok('A trusted database session (SQL editor, migrations) can still read it',
  (select count(*) >= 0 from public.approval_routing_issues()));

-- ---------- 4. nothing signed-in users need was lost ----------
select test.ok('Every function the app calls as a signed-in user is still executable by authenticated',
  not exists (
    select 1 from unnest(array[
    'accept_timesheet_suggestion',
    'add_holiday',
    'admin_account_impacts',
    'admin_email_in_use',
    'admin_record_account_created',
    'approval_counts',
    'approval_records',
    'approval_routing_issues',
    'assign_project_member',
    'calendar_feed',
    'can_decide_leave',
    'can_decide_request',
    'cancel_leave',
    'capacity_allocation_breakdown',
    'capacity_forecast',
    'capacity_plan',
    'clear_employee_schedule',
    'decide_leave',
    'decide_leave_cancellation',
    'decide_timesheet_day',
    'dismiss_timesheet_suggestion',
    'employee_working_minutes_between',
    'holiday_change_impact',
    'is_active_admin',
    'jira_sites_for_mapping',
    'leave_assist_calendar',
    'leave_balance',
    'leave_balances_export',
    'leave_calendar_remove_future',
    'leave_calendar_retry',
    'leave_policy_impact',
    'leave_request_preview',
    'leave_schedule_drift',
    'my_approver',
    'my_loggable_projects',
    'org_overview',
    'payroll_export',
    'person_days',
    'project_effort_export',
    'project_hours',
    'remove_holiday',
    'remove_jira_project_mapping',
    'remove_project_allocation',
    'report_departments',
    'request_leave_cancellation',
    'resolve_time_leave_conflict',
    'revoke_calendar_feed',
    'rotate_calendar_feed',
    'save_leave_policies',
    'save_reminder_settings',
    'schedule_change_impact',
    'select_jira_site',
    'set_employee_schedule',
    'set_jira_project_mapping',
    'set_leave_calendar_sync',
    'set_project_allocation',
    'submit_timesheet_day',
    'team_availability',
    'team_leave_clash',
    'timesheet_date_open',
    'timesheet_day_context',
    'timesheet_day_editable',
    'unassign_project_member',
    'utilisation_overview'
    ]) as want(fn)
    where not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                      where n.nspname = 'public' and p.proname = want.fn)
       or exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname = want.fn and not has_function_privilege('authenticated', p.oid, 'execute'))),
  'a function the app calls is missing or no longer executable');
select test.ok('service_role keeps the helpers it could run before (org_today)',
  has_function_privilege('service_role', 'public.org_today()', 'execute'));
select test.ok('service_role keeps the reminder functions',
  has_function_privilege('service_role', 'public.reminders_due(date)', 'execute')
  and has_function_privilege('service_role', 'public.record_reminder(uuid,text,date,text,text,text,text,text)', 'execute'));
select test.ok('anon holds no table privilege either',
  not exists (select 1 from information_schema.role_table_grants where grantee = 'anon' and table_schema = 'public'));

-- tidy up the accounts and the stand-in login role this file made
drop owned by u25_api;
drop role u25_api;
delete from public.profiles where id::text like '25000000-%';
delete from auth.users where id::text like '25000000-%';

\o
\echo ===== UPDATE 0025 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more UPDATE 0025 tests failed.';
  end if;
end $$;
