-- Local only; existing 109 and 111 fixtures; before migration 0029.
do $$ begin
  if to_regclass('test.results') is null or exists(select 1 from pg_roles where rolname in ('supabase_admin','supabase_auth_admin')) then raise exception 'Local database only.'; end if;
end $$;
truncate test.results;
select test.login(test.pm27('d1')); set role authenticated;
select test.err('0028 reproduces UI INSERT RETURNING id error',
  $$insert into public.projects(code,name,description,pm_id,planned_hours,prior_hours)
    values('NEW29PRE','Before repair','Local test',auth.uid(),20,0) returning id$$,
  'row-level security');
select test.ok('Failed INSERT RETURNING left no project',not exists (select 1 from public.projects where code='NEW29PRE'));
reset role; select test.logout();
select test.ok('Failed INSERT RETURNING rolled back on database',not exists (select 1 from public.projects where code='NEW29PRE'));
do $$ begin if exists(select 1 from test.results where not pass) then raise exception 'UPDATE 0029 reproduction assertion failed'; end if; end $$;
