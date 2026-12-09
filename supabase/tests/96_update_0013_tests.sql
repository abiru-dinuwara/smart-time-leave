-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0013: work outside planned project dates (BUG-005 / STLA-097) and
-- authorised allowance exceptions (BUG-004 / STLA-084).
-- Runs on a database with every migration applied (0001 … 0013).
-- Uses its own accounts (prefix 0d…) and the real clock.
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
create or replace function test.g(p text) returns uuid language sql immutable as $$
  select ('0d000000-0000-0000-0000-0000000000' || p)::uuid
$$;
grant execute on function test.g(text) to authenticated;
-- leave_policy_impact / save_leave_policies fixtures need test.policy_fixture() on fresh databases too
create or replace function test.policy_fixture() returns jsonb language sql stable as $$
  select jsonb_agg(jsonb_build_object('type', type, 'days_per_year', days_per_year, 'note', note)) from public.leave_policies
$$;
grant execute on function test.policy_fixture() to authenticated;

-- the upgrade-path database restricts sign-ups to one domain: lift it for these accounts, restored below
create temp table u13_dom as select allowed_email_domain from public.org_settings where id;
update public.org_settings set allowed_email_domain = null where id;
insert into auth.users(id, email, raw_user_meta_data) values
 (test.g('f1'), 'ceo@u13.test',  '{"full_name":"U13 CEO"}'),
 (test.g('c1'), 'chro@u13.test', '{"full_name":"U13 CHRO"}'),
 (test.g('a1'), 'hr@u13.test',   '{"full_name":"U13 HR"}'),
 (test.g('b1'), 'mgr@u13.test',  '{"full_name":"U13 Manager"}'),
 (test.g('d1'), 'pm@u13.test',   '{"full_name":"U13 PM"}'),
 (test.g('e1'), 'emp@u13.test',  '{"full_name":"U13 Employee"}');
select test.noerr('Setup: hierarchy for 0013',
  $$select public.operator_set_role(test.g('f1'), 'ceo', null),
           public.operator_set_role(test.g('c1'), 'chro', test.g('f1')),
           public.operator_set_role(test.g('a1'), 'hr', test.g('c1')),
           public.operator_set_role(test.g('b1'), 'manager', test.g('c1')),
           public.operator_set_role(test.g('d1'), 'pm', test.g('b1')),
           public.operator_set_role(test.g('e1'), 'employee', test.g('b1'))$$);

-- Projects: one that starts in the future, one whose deadline has passed, one in range, one without dates.
insert into public.projects(code, name, pm_id, start_date, deadline) values
 ('U13FUT', 'Starts later',  test.g('d1'), public.org_today() + 5,  public.org_today() + 60),
 ('U13PST', 'Deadline gone', test.g('d1'), public.org_today() - 60, public.org_today() - 1),
 ('U13IN',  'In range',      test.g('d1'), public.org_today() - 5,  public.org_today() + 5),
 ('U13ND',  'No dates',      test.g('d1'), null, null);
insert into public.project_members(project_id, employee_id)
  select id, test.g('e1') from public.projects where code like 'U13%';

-- ---------------------------------------------------------------------
-- BUG-005: work outside planned project dates
-- ---------------------------------------------------------------------
select test.login(test.g('e1')); set role authenticated;
select test.err('BUG-005 Work before the project start date without an explanation is refused with a clear warning',
  $$insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min)
    values (auth.uid(), public.org_today(), (select id from public.projects where code = 'U13FUT'), 'Prep', 'Early setup', '09:00', '10:00', 0)$$,
  'outside the planned dates of project U13FUT');
select test.err('BUG-005 A too-short explanation is refused',
  $$insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min, outside_dates_note)
    values (auth.uid(), public.org_today(), (select id from public.projects where code = 'U13FUT'), 'Prep', 'Early setup', '09:00', '10:00', 0, 'early')$$,
  'at least 10 characters');
select test.noerr('BUG-005 Legitimate work before the start date is accepted with an explanation',
  $$insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min, outside_dates_note)
    values (auth.uid(), public.org_today(), (select id from public.projects where code = 'U13FUT'), 'Prep', 'Early setup', '09:00', '10:00', 0, 'Kick-off moved forward by the client')$$);
select test.err('BUG-005 Work after the project deadline without an explanation is refused',
  $$insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min)
    values (auth.uid(), public.org_today(), (select id from public.projects where code = 'U13PST'), 'Fix', 'Late fix', '10:00', '11:00', 0)$$,
  'deadline');
select test.noerr('PRESERVE Work inside the planned dates needs no explanation',
  $$insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min)
    values (auth.uid(), public.org_today(), (select id from public.projects where code = 'U13IN'), 'Build', 'Feature work', '11:00', '12:00', 0)$$);
select test.noerr('PRESERVE Projects without planned dates need no explanation',
  $$insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min)
    values (auth.uid(), public.org_today(), (select id from public.projects where code = 'U13ND'), 'Ops', 'Support', '12:00', '13:00', 0)$$);
select test.ok('PRESERVE An explanation sent for an in-range entry is not stored',
  (select outside_dates_note is null from public.time_entries te join public.projects p on p.id = te.project_id where p.code = 'U13IN' and te.user_id = auth.uid()));
select test.ok('BUG-005 The explanation is stored with the entry',
  (select outside_dates_note = 'Kick-off moved forward by the client' from public.time_entries te join public.projects p on p.id = te.project_id where p.code = 'U13FUT' and te.user_id = auth.uid()));
select test.err('BUG-005 Moving an in-range entry to an out-of-range project needs an explanation',
  $$update public.time_entries set project_id = (select id from public.projects where code = 'U13PST')
    where user_id = auth.uid() and project_id = (select id from public.projects where code = 'U13IN')$$,
  'outside the planned dates');
reset role; select test.logout();

select test.ok('BUG-005 The project manager is notified for review',
  exists (select 1 from public.notifications where user_id = test.g('d1') and text like '%outside the planned project dates%Kick-off moved forward%'));
select test.ok('SEC The trigger function is not callable by app users',
  not has_function_privilege('authenticated', 'public.time_entries_project_dates()', 'execute'));

-- ---------------------------------------------------------------------
-- BUG-004: allowance reductions below committed leave
-- ---------------------------------------------------------------------
select test.login(test.g('e1')); set role authenticated;
insert into public.leave_requests(user_id, type, start_date, end_date, reason, status)
  values (auth.uid(), 'casual', public.org_today() + 20, public.org_today() + 24, 'Family event', 'pending');
reset role; select test.logout();
create temp table u13_before as select type, days_per_year from public.leave_policies;
grant select on u13_before to authenticated;

select test.login(test.g('a1')); set role authenticated;
select test.err('BUG-004 HR: reducing casual leave below approved + pending is refused without an authorised exception',
  $$select public.save_leave_policies((select jsonb_agg(case when e->>'type' = 'casual' then e || '{"days_per_year": 0}' else e end)
                                        from jsonb_array_elements(test.policy_fixture()) e), false)$$,
  'Nothing was saved');
select test.ok('BUG-004 Nothing changed after the refusal',
  not exists (select 1 from public.leave_policies p join u13_before b using (type) where p.days_per_year is distinct from b.days_per_year));
select test.noerr('BUG-004 HR: the same reduction is saved when confirmed as an authorised exception',
  $$select public.save_leave_policies((select jsonb_agg(case when e->>'type' = 'casual' then e || '{"days_per_year": 0}' else e end)
                                        from jsonb_array_elements(test.policy_fixture()) e), true)$$);
select test.ok('BUG-004 The reduced allowance is saved', (select days_per_year = 0 from public.leave_policies where type = 'casual'));
reset role; select test.logout();
select test.ok('BUG-004 The authorised exception is recorded in the audit log with the actor',
  exists (select 1 from public.audit_logs where action = 'Leave allowance exception authorised' and actor_id = test.g('a1') and detail like 'casual %'));
select test.ok('PRESERVE The pending request is not changed', exists (select 1 from public.leave_requests where user_id = test.g('e1') and type = 'casual' and status = 'pending'));

select test.login(test.g('c1')); set role authenticated;
select test.noerr('BUG-004 CHRO can save allowances (no reduction, no exception needed)',
  $$select public.save_leave_policies((select jsonb_agg(case when e->>'type' = 'casual' then e || '{"days_per_year": 10}' else e end)
                                        from jsonb_array_elements(test.policy_fixture()) e), false)$$);
select test.ok('BUG-004 CHRO change saved', (select days_per_year = 10 from public.leave_policies where type = 'casual'));
reset role; select test.logout();

select test.login(test.g('b1')); set role authenticated;
select test.err('SEC A Manager cannot save allowances', $$select public.save_leave_policies(test.policy_fixture(), true)$$, 'Only HR or the CHRO');
reset role; select test.logout();
select test.login(test.g('f1')); set role authenticated;
select test.err('SEC The CEO cannot save allowances', $$select public.save_leave_policies(test.policy_fixture(), true)$$, 'Only HR or the CHRO');
reset role; select test.logout();

-- restore the original allowances and sign-up domain for any later suite
update public.leave_policies p set days_per_year = b.days_per_year from u13_before b where b.type = p.type;
update public.org_settings set allowed_email_domain = (select allowed_email_domain from u13_dom) where id;

\o
\echo ===== UPDATE 0013 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more UPDATE 0013 tests failed.';
  end if;
end $$;
