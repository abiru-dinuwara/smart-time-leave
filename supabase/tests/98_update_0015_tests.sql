-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0015: the owning Project Manager edits project details; nobody
-- else can; the code, owner, id and creation date are fixed for app users.
-- Runs on a database with every migration applied (0001 … 0015).
-- Uses its own accounts (prefix 0f…). Safe to run more than once.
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
create or replace function test.k(p text) returns uuid language sql immutable as $$
  select ('0f000000-0000-0000-0000-0000000000' || p)::uuid
$$;
grant execute on function test.k(text) to authenticated;

create temp table u15_dom as select allowed_email_domain from public.org_settings where id;
update public.org_settings set allowed_email_domain = null where id;
insert into auth.users(id, email, raw_user_meta_data) values
 (test.k('f1'), 'ceo@u15.test',   '{"full_name":"U15 CEO"}'),
 (test.k('c1'), 'chro@u15.test',  '{"full_name":"U15 CHRO"}'),
 (test.k('a1'), 'hr@u15.test',    '{"full_name":"U15 HR"}'),
 (test.k('b1'), 'mgr@u15.test',   '{"full_name":"U15 Manager"}'),
 (test.k('d1'), 'pm@u15.test',    '{"full_name":"U15 PM"}'),
 (test.k('d2'), 'pm2@u15.test',   '{"full_name":"U15 Other PM"}'),
 (test.k('a7'), 'lead@u15.test',  '{"full_name":"U15 Leader"}'),
 (test.k('e1'), 'emp@u15.test',   '{"full_name":"U15 Employee"}')
on conflict (id) do nothing;
select public.operator_set_role(test.k('f1'), 'ceo', null, 'u15');
select public.operator_set_role(test.k('c1'), 'chro', test.k('f1'), 'u15');
select public.operator_set_role(test.k('a1'), 'hr', test.k('c1'), 'u15');
select public.operator_set_role(test.k('b1'), 'manager', test.k('c1'), 'u15');
select public.operator_set_role(test.k('d1'), 'pm', test.k('b1'), 'u15');
select public.operator_set_role(test.k('d2'), 'pm', test.k('b1'), 'u15');
select public.operator_set_role(test.k('a7'), 'leader', test.k('b1'), 'u15');
select public.operator_set_role(test.k('e1'), 'employee', test.k('b1'), 'u15');
update public.profiles set active = true where id::text like '0f000000-%';

delete from public.projects where code = 'U15NEW';
insert into public.projects(id, code, name, description, pm_id, start_date, deadline, planned_hours, prior_hours)
values (test.k('0a'), 'U15A', 'Original name', 'Original text', test.k('d1'), '2031-01-01', '2031-06-30', 100, 5)
on conflict (id) do update set name = excluded.name, description = excluded.description, pm_id = excluded.pm_id, status = 'active',
  start_date = excluded.start_date, deadline = excluded.deadline, planned_hours = excluded.planned_hours, prior_hours = excluded.prior_hours;
insert into public.project_members(project_id, employee_id)
select test.k('0a'), test.k('e1') where not exists (select 1 from public.project_members where project_id = test.k('0a') and employee_id = test.k('e1') and active);

-- 1. Privileges ----------------------------------------------------------------
select test.ok('PRIV authenticated has no table-wide UPDATE on projects', not has_table_privilege('authenticated', 'public.projects', 'UPDATE'));
select test.ok('PRIV anon cannot update projects', not has_table_privilege('anon', 'public.projects', 'UPDATE')
  and not has_column_privilege('anon', 'public.projects', 'name', 'UPDATE'));
select test.ok('PRIV editable columns are updatable',
  (select bool_and(has_column_privilege('authenticated', 'public.projects', c, 'UPDATE'))
     from unnest(array['name', 'description', 'start_date', 'deadline', 'planned_hours', 'prior_hours', 'status']) c));
select test.ok('PRIV code, id, pm_id, created_at are not updatable',
  (select bool_and(not has_column_privilege('authenticated', 'public.projects', c, 'UPDATE'))
     from unnest(array['code', 'id', 'pm_id', 'created_at']) c));
select test.ok('PRIV SELECT and INSERT unchanged',
  has_table_privilege('authenticated', 'public.projects', 'SELECT') and has_table_privilege('authenticated', 'public.projects', 'INSERT'));

-- 2. Owning PM edits details -------------------------------------------------------
select test.login(test.k('d1')); set role authenticated;
with u as (
  update public.projects
     set name = 'Renamed project', description = 'New text', start_date = '2031-02-01', deadline = '2031-09-30',
         planned_hours = 250.5, prior_hours = 12
   where id = test.k('0a') returning code)
select test.ok('EDIT owning PM updates name, description, dates and hours', (select count(*) = 1 and min(code) = 'U15A' from u));
select test.ok('EDIT values saved',
  (select name = 'Renamed project' and description = 'New text' and start_date = '2031-02-01' and deadline = '2031-09-30'
          and planned_hours = 250.5 and prior_hours = 12 from public.projects where id = test.k('0a')));
select test.noerr('EDIT owning PM can clear the dates', $$update public.projects set start_date = null, deadline = null where id = test.k('0a')$$);
select test.err('EDIT code cannot be changed', $$update public.projects set code = 'U15B' where id = test.k('0a')$$, 'permission denied');
select test.err('EDIT owner cannot be changed', $$update public.projects set pm_id = test.k('d2') where id = test.k('0a')$$, 'permission denied');
select test.err('EDIT id cannot be changed', $$update public.projects set id = gen_random_uuid() where id = test.k('0a')$$, 'permission denied');
select test.err('EDIT created_at cannot be changed', $$update public.projects set created_at = now() - interval '1 year' where id = test.k('0a')$$, 'permission denied');
select test.err('EDIT deadline before start is refused',
  $$update public.projects set start_date = '2031-05-01', deadline = '2031-04-01' where id = test.k('0a')$$, 'deadline cannot be before');
select test.err('EDIT blank name is refused', $$update public.projects set name = '   ' where id = test.k('0a')$$, 'name');
select test.err('EDIT name over 120 characters is refused', $$update public.projects set name = repeat('x', 121) where id = test.k('0a')$$, '120');
select test.err('EDIT description over 1,000 characters is refused', $$update public.projects set description = repeat('x', 1001) where id = test.k('0a')$$, '1.?000');
select test.err('EDIT negative planned hours are refused', $$update public.projects set planned_hours = -1 where id = test.k('0a')$$, 'check constraint');
select test.err('EDIT negative earlier hours are refused', $$update public.projects set prior_hours = -1 where id = test.k('0a')$$, 'check constraint');
select test.noerr('EDIT archive still works', $$update public.projects set status = 'archived' where id = test.k('0a')$$);
select test.noerr('EDIT details of an archived project can be corrected', $$update public.projects set name = 'Renamed project' where id = test.k('0a')$$);
select test.noerr('EDIT reactivate still works', $$update public.projects set status = 'active' where id = test.k('0a')$$);
select test.noerr('EDIT PM still creates a project (INSERT … RETURNING)',
  $$insert into public.projects(code, name, pm_id) values ('U15NEW', 'New', auth.uid()) returning id$$);
reset role; select test.logout();

select test.ok('AUDIT each edit is in the audit log',
  exists (select 1 from public.audit_logs where action = 'Project update' and detail = 'U15A Renamed project' and actor_id = test.k('d1')));
select test.ok('EDIT failed changes left the project as saved',
  (select code = 'U15A' and pm_id = test.k('d1') and name = 'Renamed project' and status = 'active' and planned_hours = 250.5
     from public.projects where id = test.k('0a')));

-- 3. Nobody else can edit ----------------------------------------------------------
create temp table u15_others(who text, id uuid);
insert into u15_others values
 ('Other PM', test.k('d2')), ('HR', test.k('a1')), ('CHRO', test.k('c1')), ('CEO', test.k('f1')),
 ('Manager', test.k('b1')), ('Team Leader', test.k('a7')), ('Employee (team member)', test.k('e1'));
grant select on u15_others to authenticated;

do $others$
declare o record; n int;
begin
  for o in select who, id from u15_others loop
    perform test.login(o.id);
    set local role authenticated;
    begin
      with u as (update public.projects set name = 'Hijacked', planned_hours = 1 where id = test.k('0a') returning 1)
      select count(*) into n from u;
      perform test.ok('DENY ' || o.who || ' cannot edit project details', n = 0, n || ' row(s) changed');
    exception when others then
      perform test.ok('DENY ' || o.who || ' cannot edit project details', true);
    end;
    reset role;
  end loop;
  perform test.logout();
end $others$;
select test.ok('DENY project unchanged after the other roles tried',
  (select name = 'Renamed project' and planned_hours = 250.5 from public.projects where id = test.k('0a')));

-- 4. Removing the PM role ends editing --------------------------------------------
select public.operator_set_role(test.k('d1'), 'employee', test.k('b1'), 'u15');
select test.login(test.k('d1')); set role authenticated;
with u as (update public.projects set name = 'After role change' where id = test.k('0a') returning 1)
select test.ok('DENY a former PM can no longer edit their old project', (select count(*) = 0 from u));
reset role; select test.logout();
select public.operator_set_role(test.k('d1'), 'pm', test.k('b1'), 'u15');

update public.org_settings set allowed_email_domain = (select allowed_email_domain from u15_dom) where id;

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
