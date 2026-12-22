-- LOCAL TEST FILE. Run through run_local_tests.sh on a throwaway database.
do $$ begin
  if to_regclass('test.results') is null or exists (
    select 1 from pg_roles where rolname in ('supabase_admin', 'supabase_auth_admin')
  ) then
    raise exception 'Run this test only against the temporary local test database.';
  end if;
end $$;

create function test.policy_fixture() returns jsonb language sql stable as $$
  select jsonb_agg(jsonb_build_object('type', type, 'days_per_year', days_per_year, 'note', note))
  from public.leave_policies
$$;
grant execute on function test.policy_fixture() to authenticated;

\o /dev/null
truncate test.results;
select test.login('00000000-0000-0000-0000-0000000000e1');
set role authenticated;
select test.err('Employee cannot save leave policies', $$select public.save_leave_policies(test.policy_fixture())$$,
  'Only HR or administrators');
reset role;

select test.login('00000000-0000-0000-0000-0000000000a1');
set role authenticated;
select test.noerr('HR saves all leave policies in one request',
  $$select public.save_leave_policies((
    select jsonb_agg(p || '{"note":"Updated policy"}'::jsonb) from jsonb_array_elements(test.policy_fixture()) as p
  ))$$);
select test.err('A duplicate policy type causes the entire save to roll back',
  $$select public.save_leave_policies((
    select jsonb_agg(p || jsonb_build_object('type', 'annual', 'note', 'Invalid update'))
    from jsonb_array_elements(test.policy_fixture()) as p
  ))$$, 'one policy for each leave type');
select test.ok('All policy changes are retained after the rejected save',
  (select count(*) = 5 and bool_and(note = 'Updated policy') from public.leave_policies));
reset role;

\o
\echo ===== UPDATE 0007 RESULTS =====
select name, pass, detail from test.results order by n;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more update 0007 tests failed.';
  end if;
end $$;
