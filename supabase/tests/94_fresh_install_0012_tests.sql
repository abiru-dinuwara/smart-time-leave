-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- Fresh install: EVERY migration file (0001 … 0012, including
-- 0006_five_day_timesheet_lock_project_dashboard.sql) on an empty database,
-- run after 92_fresh_install_0011_tests.sql on the same database (reuses its
-- hierarchy: CEO f1 > CHRO c1 > Manager b1 > Employee e1, admin a1).
-- This is the configuration in which BUG-001 (PM cannot create a project)
-- was reproduced: project reads go through can_read_project(id).
-- Uses the real clock.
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
create or replace function test.f(p text) returns uuid language sql immutable as $$
  select ('0b000000-0000-0000-0000-0000000000' || p)::uuid
$$;
create temp table t12f (k text primary key, v bigint);
grant all on t12f to authenticated;

select test.ok('Fresh 0012: five-day project visibility is in place', to_regprocedure('public.can_read_project(uuid)') is not null);
select test.ok('Fresh 0012: projects_read accepts the row''s own PM and keeps can_read_project',
  (select qual from pg_policies where tablename = 'projects' and policyname = 'projects_read') = '(is_member() AND ((pm_id = auth.uid()) OR can_read_project(id)))');

insert into auth.users(id, email, raw_user_meta_data) values
 (test.f('d1'), 'pm@fresh12.test',   '{"full_name":"Fresh PM"}'),
 (test.f('d2'), 'pm2@fresh12.test',  '{"full_name":"Fresh PM Two"}'),
 (test.f('a2'), 'hr@fresh12.test',   '{"full_name":"Fresh HR"}'),
 (test.f('e2'), 'emp2@fresh12.test', '{"full_name":"Fresh Outsider"}');
select test.noerr('Setup: PM, second PM, HR and an unrelated employee',
  $$select public.operator_set_role(test.f('d1'), 'pm', test.f('b1')),
           public.operator_set_role(test.f('d2'), 'pm', test.f('b1')),
           public.operator_set_role(test.f('a2'), 'hr', test.f('c1')),
           public.operator_set_role(test.f('e2'), 'employee', test.f('b1'))$$);

-- ---- BUG-001: the PM creates a project exactly as PostgREST does (INSERT … RETURNING)
select test.login(test.f('d1')); set role authenticated;
select test.noerr('STLA-095 BUG-001 PM creates a project with INSERT … RETURNING (five-day visibility installed)',
  $$with x as (insert into public.projects(code, name, pm_id, planned_hours, prior_hours)
               values ('FR12A', 'Fresh 0012 project', auth.uid(), 0, 0) returning id)
    insert into t12f select 'created', count(*) from x$$);
select test.ok('STLA-095 Exactly one row was returned to the PM', (select v from t12f where k = 'created') = 1);
select test.ok('STLA-095 The PM sees the project in the list afterwards', exists (select 1 from public.projects where code = 'FR12A'));
select test.noerr('STLA-096 Optional dates / zero hours accepted', $$insert into public.projects(code, name, pm_id) values ('FR12B', 'No dates', auth.uid()) returning id$$);
select test.err('STLA-097 PM cannot create a project owned by another PM',
  $$insert into public.projects(code, name, pm_id) values ('FR12C', 'Other', test.f('d2')) returning id$$, 'row-level security');
reset role; select test.login(test.f('d2')); set role authenticated;
select test.ok('SEC Another PM does not see a project they are not on (isolation kept)', not exists (select 1 from public.projects where code = 'FR12A'));
reset role; select test.login(test.f('e2')); set role authenticated;
select test.ok('SEC An unrelated Employee does not see the project', not exists (select 1 from public.projects where code = 'FR12A'));
select test.err('SEC An Employee cannot create projects',
  $$insert into public.projects(code, name, pm_id) values ('FR12D', 'Emp', auth.uid()) returning id$$, 'row-level security');
reset role; select test.logout();
insert into public.project_members(project_id, employee_id) select id, test.f('e2') from public.projects where code = 'FR12A';
select test.login(test.f('e2')); set role authenticated;
select test.ok('PRESERVE A project member sees the project', exists (select 1 from public.projects where code = 'FR12A'));

-- ---- Leadership roles that have the Projects menu
reset role; select test.login(test.f('c1')); set role authenticated;
select test.ok('BUG-001 CHRO can read projects (was 0: retired Leadership role)', exists (select 1 from public.projects where code = 'FR12A'));
reset role; select test.login(test.f('f1')); set role authenticated;
select test.ok('BUG-001 CEO can read projects (was 0: retired Leadership role)', exists (select 1 from public.projects where code = 'FR12A'));
reset role; select test.login(test.f('a2')); set role authenticated;
select test.ok('PRESERVE HR can read projects', exists (select 1 from public.projects where code = 'FR12A'));
reset role; select test.login(test.f('a1')); set role authenticated;
select test.ok('PRESERVE System Administrator can read projects', exists (select 1 from public.projects where code = 'FR12A'));

-- ---- Legacy five-day RPCs are no longer callable
reset role; select test.login(test.f('a1')); set role authenticated;
select test.err('SEC timesheet_calendar is no longer callable (exposed personal leave to the System Administrator)',
  $$select * from public.timesheet_calendar(public.org_today() - 7, public.org_today(), test.f('e1'))$$, 'permission denied');
reset role; select test.login(test.f('b1')); set role authenticated;
select test.err('SEC reopen_timesheet_day is no longer callable', $$select public.reopen_timesheet_day(test.f('e1'), public.org_today(), 'x')$$, 'permission denied');
select test.err('SEC team_frozen_days is no longer callable', $$select * from public.team_frozen_days(7)$$, 'permission denied');

-- ---- Historical corrections behave the same on a fresh install (real clock)
reset role; select test.login(test.f('a2')); set role authenticated;
select test.err('BUG-002 Fresh: past schedule date without a reason is refused',
  $$select public.set_employee_schedule(test.f('e1'), public.org_today() - 10, '{1,2,3,4,5}', 540, 720, 780, 1020, '', true)$$, 'needs a reason');
select test.noerr('BUG-002 Fresh: past schedule date with acknowledgement and reason is saved',
  $$select public.set_employee_schedule(test.f('e1'), public.org_today() - 10, '{1,2,3,4,5}', 540, 720, 780, 1020, 'Fresh install correction test', true)$$);
select test.noerr('BUG-002 Fresh: future holiday added without a reason', $$select public.add_holiday(public.org_today() + 40, 'Fresh holiday')$$);
select test.err('BUG-002 Fresh: past holiday needs the acknowledgement',
  $$select public.add_holiday(public.org_today() - 40, 'Fresh past', 'Fresh install correction test')$$, 'historical correction');
reset role; select test.logout();

\o
\echo ===== FRESH INSTALL 0012 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more fresh-install 0012 tests failed.';
  end if;
end $$;
