-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0020: Jira connection (sites), Jira worklog / activity suggestions, Jira project mappings,
-- accept / dismiss for Jira items, overlaps with Google meetings, leave, permissions, disconnect.
-- Runs on a database with every migration applied (0001 … 0020). Uses its own accounts (prefix 0f…).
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
create or replace function test.j(p text) returns uuid language sql immutable as $$
  select ('20200000-0000-0000-0000-0000000000' || p)::uuid
$$;
grant execute on function test.j(text) to authenticated;

create temp table u20_org as select allowed_email_domain from public.org_settings where id;
update public.org_settings set allowed_email_domain = null where id;

insert into auth.users(id, email, raw_user_meta_data) values
 (test.j('f1'), 'ceo@u20.test',  '{"full_name":"U20 CEO"}'),
 (test.j('c1'), 'chro@u20.test', '{"full_name":"U20 CHRO"}'),
 (test.j('c2'), 'hr@u20.test',   '{"full_name":"U20 HR"}'),
 (test.j('b1'), 'mgr@u20.test',  '{"full_name":"U20 Manager"}'),
 (test.j('d1'), 'pm1@u20.test',  '{"full_name":"U20 PM One"}'),
 (test.j('d2'), 'pm2@u20.test',  '{"full_name":"U20 PM Two"}'),
 (test.j('a1'), 'adm@u20.test',  '{"full_name":"U20 Admin"}'),
 (test.j('e1'), 'emp1@u20.test', '{"full_name":"U20 Employee One"}'),
 (test.j('e2'), 'emp2@u20.test', '{"full_name":"U20 Employee Two"}'),
 (test.j('e3'), 'emp3@u20.test', '{"full_name":"U20 Employee Three"}')
on conflict (id) do nothing;
select public.operator_set_role(test.j('f1'), 'ceo', null, 'u20');
select public.operator_set_role(test.j('c1'), 'chro', test.j('f1'), 'u20');
select public.operator_set_role(test.j('c2'), 'hr', test.j('c1'), 'u20');
select public.operator_set_role(test.j('b1'), 'manager', test.j('c1'), 'u20');
select public.operator_set_role(test.j('d1'), 'pm', test.j('b1'), 'u20');
select public.operator_set_role(test.j('d2'), 'pm', test.j('b1'), 'u20');
select public.operator_set_role(test.j('a1'), 'admin', null, 'u20');
select public.operator_set_role(test.j('e1'), 'employee', test.j('b1'), 'u20');
select public.operator_set_role(test.j('e2'), 'employee', test.j('b1'), 'u20');
select public.operator_set_role(test.j('e3'), 'employee', test.j('b1'), 'u20');
update public.profiles set active = true, emp_no = 'U20-' || right(id::text, 2) where id::text like '20200000-%';

create or replace function test.pid(c text) returns uuid language sql stable security definer as $$ select id from public.projects where code = c $$;
create or replace function test.sid(p_user uuid, ext text) returns uuid language sql stable security definer as $$
  select id from public.timesheet_suggestions where user_id = p_user and external_event_id = ext order by created_at limit 1 $$;
create or replace function test.sstat(p_user uuid, ext text) returns text language sql stable security definer as $$
  select status from public.timesheet_suggestions where user_id = p_user and external_event_id = ext order by created_at limit 1 $$;
create or replace function test.nsug(p_user uuid) returns int language sql stable security definer as $$
  select count(*)::int from public.timesheet_suggestions where user_id = p_user $$;
create or replace function test.nent(p_user uuid) returns int language sql stable security definer as $$
  select count(*)::int from public.time_entries where user_id = p_user and work_date = public.org_today() $$;
create or replace function test.mid(k text, site text) returns uuid language sql stable security definer as $$
  select id from public.jira_project_mappings where jira_project_key = k and site_id = site $$;
create or replace function test.witem(ext text, ikey text, jkey text, title text, st text, en text) returns jsonb language sql immutable as $$
  select jsonb_build_object('external_id', ext, 'kind', 'worklog', 'issue_key', ikey, 'jira_project_key', jkey, 'title', title,
                            'task', ikey || ' - ' || title, 'description', 'Jira worklog ' || ikey, 'start_time', st, 'end_time', en) $$;
create or replace function test.aitem(ext text, ikey text, jkey text, title text) returns jsonb language sql immutable as $$
  select jsonb_build_object('external_id', ext, 'kind', 'activity', 'issue_key', ikey, 'jira_project_key', jkey, 'title', ikey || ' ' || title || ' - moved to Done',
                            'task', ikey || ' - ' || title, 'description', 'Jira activity: moved to Done', 'activity_at', (public.org_today()::timestamp + interval '15 hours 30 minutes')::text || '+00') $$;
grant execute on all functions in schema test to authenticated, service_role;
grant usage on schema test to service_role;
grant insert, select on test.results to service_role;
grant usage on sequence test.results_n_seq to service_role;

-- projects: e1 and e3 work on U20A (PM d1); e2 only on U20B (PM d1); U20C belongs to PM d2
select test.login(test.j('d1')); set role authenticated;
insert into public.projects(code, name, pm_id) values ('U20A', 'U20 Payroll', auth.uid());
insert into public.projects(code, name, pm_id) values ('U20B', 'U20 HRM', auth.uid());
select public.assign_project_member(test.pid('U20A'), test.j('e1'));
select public.assign_project_member(test.pid('U20A'), test.j('e3'));
select public.assign_project_member(test.pid('U20B'), test.j('e2'));
reset role; select test.logout();
select test.login(test.j('d2')); set role authenticated;
insert into public.projects(code, name, pm_id) values ('U20C', 'U20 Other', auth.uid());
reset role; select test.logout();

-- =====================================================================
-- A. Schema and privileges
-- =====================================================================
select test.ok('SCHEMA the mapping table has row-level security, and signed-out visitors have no access',
  (select relrowsecurity from pg_class where oid = 'public.jira_project_mappings'::regclass)
  and not has_table_privilege('anon', 'public.jira_project_mappings', 'select'));
select test.ok('SCHEMA signed-in browsers can only READ mappings (no direct write)',
  has_table_privilege('authenticated', 'public.jira_project_mappings', 'select')
  and not has_table_privilege('authenticated', 'public.jira_project_mappings', 'insert,update,delete'));
select test.ok('PRIV the Jira server functions run for the service role only',
  not exists (
    select 1 from unnest(array['public.integration_connection_save(uuid,text,text,text,text,text,text,timestamptz,jsonb)',
      'public.integration_connection_remove(uuid,text)', 'public.sync_jira_suggestions(uuid,text,date,jsonb)']) f
    where has_function_privilege('authenticated', f, 'execute') or has_function_privilege('anon', f, 'execute') or not has_function_privilege('service_role', f, 'execute')));
select test.ok('PRIV the employee functions are for signed-in people only',
  not exists (
    select 1 from unnest(array['public.jira_sites_for_mapping()', 'public.set_jira_project_mapping(uuid,text,text)',
      'public.remove_jira_project_mapping(uuid)', 'public.select_jira_site(text)']) f
    where not has_function_privilege('authenticated', f, 'execute') or has_function_privilege('anon', f, 'execute')));
select test.ok('PRIV browsers still have no privilege on the credential table and OAuth transactions',
  not (has_table_privilege('authenticated', 'public.calendar_connection_secrets', 'select,insert,update,delete')
    or has_table_privilege('authenticated', 'public.calendar_oauth_transactions', 'select,insert,update,delete')));
select test.ok('PRIV the 0019 Google server functions are unchanged (service role only)',
  not has_function_privilege('authenticated', 'public.calendar_connection_save(uuid,text,text,text,text,text,text,timestamptz)', 'execute')
  and has_function_privilege('service_role', 'public.sync_timesheet_suggestions(uuid,text,text,date,jsonb)', 'execute'));

-- =====================================================================
-- B. Jira connections: sites, isolation, re-connection
-- =====================================================================
set role service_role;
select test.err('CONN only Jira can use the generic save function',
  $$select public.integration_connection_save(test.j('e1'), 'github', 'a@b.test', 's', '', 'a', 'r', now() + interval '1 hour', '[]'::jsonb)$$, 'Unknown integration');
select test.err('CONN a missing Atlassian account id is refused',
  $$select public.integration_connection_save(test.j('e1'), 'jira', 'a@b.test', '', '', 'a', 'r', now() + interval '1 hour', '[]'::jsonb)$$, 'Missing account id');
select test.noerr('CONN e1 connects Jira and the account can use TWO sites',
  $$select public.integration_connection_save(test.j('e1'), 'jira', 'Emp1@Corp.TEST', 'acc-e1', 'read:jira-work read:jira-user read:me offline_access', 'v1.access.e1', 'v1.refresh.e1', now() + interval '1 hour',
      '[{"id":"site-1","name":"Corp","url":"https://corp.atlassian.net"},{"id":"site-2","name":"Lab","url":"https://lab.atlassian.net"}]'::jsonb)$$);
select test.ok('CONN with several sites none is chosen automatically, the account e-mail is lower case',
  (select site_id is null and connected_account_email = 'emp1@corp.test' and jsonb_array_length(sites) = 2 from public.calendar_connections where user_id = test.j('e1') and provider = 'jira'));
select test.noerr('CONN e2 connects Jira with ONE site',
  $$select public.integration_connection_save(test.j('e2'), 'jira', 'emp2@corp.test', 'acc-e2', 'read:jira-work', 'v1.access.e2', 'v1.refresh.e2', now() + interval '1 hour',
      '[{"id":"site-1","name":"Corp","url":"https://corp.atlassian.net"}]'::jsonb)$$);
select test.ok('CONN a single site is chosen automatically', (select site_id = 'site-1' and site_name = 'Corp' from public.calendar_connections where user_id = test.j('e2') and provider = 'jira'));
select test.ok('CONN the stored tokens are the encrypted values, per person',
  (select encrypted_refresh_token from public.calendar_tokens_get(test.j('e1'), 'jira')) = 'v1.refresh.e1'
  and (select encrypted_refresh_token from public.calendar_tokens_get(test.j('e2'), 'jira')) = 'v1.refresh.e2');
select test.noerr('CONN a Google connection of the same person can exist next to the Jira one',
  $$select public.calendar_connection_save(test.j('e1'), 'google_calendar', 'emp1@gmail.test', 'sub-e1', 'cal', 'v1.g.access', 'v1.g.refresh', now() + interval '1 hour')$$);
reset role;

select test.login(test.j('e1')); set role authenticated;
select test.ok('RLS e1 sees only their own two connections (Jira and Google)', (select count(*) from public.calendar_connections) = 2
  and not exists (select 1 from public.calendar_connections where user_id <> auth.uid()));
select test.err('RLS e1 cannot read the credential table', $$select * from public.calendar_connection_secrets$$, 'permission denied');
select test.err('SITE a site the account cannot use is refused', $$select public.select_jira_site('site-999')$$, 'not one of the sites');
select public.select_jira_site('site-2') as r \gset
select test.ok('SITE e1 chooses site-2', :'r' = 't'
  and (select site_id = 'site-2' and site_name = 'Lab' and site_url = 'https://lab.atlassian.net' from public.calendar_connections where provider = 'jira'));
reset role; select test.logout();
select test.login(test.j('e3')); set role authenticated;
select test.ok('SITE a person without a Jira connection cannot choose a site', public.select_jira_site('site-1') = false);
select test.ok('RLS e3 sees no connection of anybody else', (select count(*) from public.calendar_connections) = 0);
reset role; select test.logout();
select test.login(test.j('d1')); set role authenticated;
select test.ok('RLS a project manager sees no employee Jira connection or token', (select count(*) from public.calendar_connections) = 0);
reset role; select test.logout();
select test.login(test.j('c2')); set role authenticated;
select test.ok('RLS HR sees no employee Jira connection', (select count(*) from public.calendar_connections) = 0);
reset role; select test.logout();

-- =====================================================================
-- C. Project mappings
-- =====================================================================
-- d1 (PM of U20A / U20B) connects Jira so the site list is available to them
set role service_role;
select public.integration_connection_save(test.j('d1'), 'jira', 'pm1@corp.test', 'acc-d1', 'read:jira-work', 'a', 'r', now() + interval '1 hour',
  '[{"id":"site-1","name":"Corp","url":"https://corp.atlassian.net"},{"id":"site-2","name":"Lab","url":"https://lab.atlassian.net"}]'::jsonb);
reset role;
select test.login(test.j('d1')); set role authenticated;
select test.ok('MAP the PM sees the sites of their own connection', (select count(*) from public.jira_sites_for_mapping()) = 2);
select test.noerr('MAP the PM maps Jira project PAY (site-1) to their project U20A', $$select public.set_jira_project_mapping(test.pid('U20A'), 'site-1', ' pay ')$$);
select test.ok('MAP the key is stored in upper case', exists (select 1 from public.jira_project_mappings where jira_project_key = 'PAY' and site_id = 'site-1' and site_name = 'Corp'));
select test.err('MAP the same Jira project of the same site cannot go to a SECOND project',
  $$select public.set_jira_project_mapping(test.pid('U20B'), 'site-1', 'PAY')$$, 'JIRA_MAPPING_CONFLICT');
select test.err('MAP repeating the same mapping is reported', $$select public.set_jira_project_mapping(test.pid('U20A'), 'site-1', 'PAY')$$, 'JIRA_MAPPING_EXISTS');
select test.noerr('MAP the same key on ANOTHER Jira site is a separate mapping', $$select public.set_jira_project_mapping(test.pid('U20B'), 'site-2', 'PAY')$$);
select test.noerr('MAP a second Jira project can be mapped to the same internal project', $$select public.set_jira_project_mapping(test.pid('U20A'), 'site-1', 'PAYX')$$);
select test.err('MAP an invalid Jira key is refused', $$select public.set_jira_project_mapping(test.pid('U20A'), 'site-1', 'p a y!')$$, 'Jira project KEY');
select test.err('MAP an unknown Jira site is refused', $$select public.set_jira_project_mapping(test.pid('U20A'), 'site-404', 'ZZZ')$$, 'Choose one of your Jira sites');
select test.err('MAP a PM cannot map a project they do not manage', $$select public.set_jira_project_mapping(test.pid('U20C'), 'site-1', 'OTH')$$, 'only manage Jira mappings');
select test.ok('MAP the PM sees the mappings of their own projects', (select count(*) from public.jira_project_mappings) = 3);
reset role; select test.logout();
select test.login(test.j('d2')); set role authenticated;
select test.ok('MAP another PM sees none of those mappings', (select count(*) from public.jira_project_mappings) = 0);
select test.ok('MAP … but may use a site already used by a mapping', (select count(*) from public.jira_sites_for_mapping()) = 2);
select test.err('MAP … and cannot remove a mapping of another PM''s project',
  $$select public.remove_jira_project_mapping(test.mid('PAY', 'site-1'))$$, 'only manage Jira mappings');
reset role; select test.logout();
select test.login(test.j('e1')); set role authenticated;
select test.ok('MAP an employee sees no mappings', (select count(*) from public.jira_project_mappings) = 0);
select test.err('MAP an employee cannot create a mapping', $$select public.set_jira_project_mapping(test.pid('U20A'), 'site-1', 'EMP')$$, 'only manage Jira mappings');
reset role; select test.logout();
select test.login(test.j('c2')); set role authenticated;
select test.noerr('MAP HR can map any project', $$select public.set_jira_project_mapping(test.pid('U20C'), 'site-1', 'OTH')$$);
reset role; select test.logout();
select test.login(test.j('d1')); set role authenticated;
select test.err('MAP a PM cannot remove HR''s mapping on a project they do not manage',
  $$select public.remove_jira_project_mapping(test.mid('OTH', 'site-1'))$$, 'only manage Jira mappings');
reset role; select test.logout();

-- =====================================================================
-- D. Import (sync) of worklogs and activity
-- =====================================================================
set role service_role;
-- Update 0026 requires an active connection before saving an import. E3 was
-- deliberately unconnected for the earlier site-selection test; connect it now
-- before the cross-person / cross-provider import fixtures below.
select public.integration_connection_save(test.j('e3'), 'jira', 'emp3@corp.test', 'acc-e3', 'read:jira-work', 'a3', 'r3', now() + interval '1 hour',
  '[{"id":"site-1","name":"Corp","url":"https://corp.atlassian.net"}]'::jsonb);
select public.calendar_connection_save(test.j('e3'), 'google_calendar', 'emp3@gmail.test', 'sub-e3', 'cal', 'ga3', 'gr3', now() + interval '1 hour');
select (public.sync_jira_suggestions(test.j('e1'), 'site-2', public.org_today(), jsonb_build_array(
   test.witem('worklog:1', 'PAY-102', 'PAY', 'Implement payroll API', '10:00', '12:00'))))->>'inserted' as r \gset
select test.ok('SYNC a worklog is imported (site-2 has PAY mapped to U20B, which e1 is not assigned to, so no project is suggested)',
  :'r' = '1' and (select suggested_project_id is null and source_kind = 'worklog' and suggested_duration_minutes = 120 and issue_key = 'PAY-102'
                    and start_time = '10:00' and end_time = '12:00' and provider = 'jira' and source_calendar_id = 'site-2'
                  from public.timesheet_suggestions where user_id = test.j('e1') and external_event_id = 'worklog:1'));
select (public.sync_jira_suggestions(test.j('e1'), 'site-1', public.org_today(), jsonb_build_array(
   test.witem('worklog:1', 'PAY-102', 'PAY', 'Implement payroll API', '10:00', '12:00'),
   test.witem('worklog:2', 'PAYX-7', 'PAYX', 'Second project', '13:00', '14:00'),
   test.witem('worklog:3', 'NEW-1', 'NEW', 'Unmapped Jira project', '15:00', '15:30'))))->>'inserted' as r \gset
select test.ok('SYNC the same worklog id on ANOTHER site is a separate row (ids are scoped to the site)',
  :'r' = '3' and (select count(*) from public.timesheet_suggestions where user_id = test.j('e1') and external_event_id = 'worklog:1') = 2);
select test.ok('SYNC a mapped Jira project gives the internal project (the person is assigned to it)',
  (select suggested_project_id = test.pid('U20A') from public.timesheet_suggestions where user_id = test.j('e1') and external_event_id = 'worklog:1' and source_calendar_id = 'site-1'));
select test.ok('SYNC an unmapped Jira project suggests no project', (select suggested_project_id is null from public.timesheet_suggestions where user_id = test.j('e1') and external_event_id = 'worklog:3'));
select (public.sync_jira_suggestions(test.j('e1'), 'site-1', public.org_today(), jsonb_build_array(
   test.witem('worklog:1', 'PAY-102', 'PAY', 'Implement payroll API', '10:00', '12:00'),
   test.witem('worklog:2', 'PAYX-7', 'PAYX', 'Second project', '13:00', '14:00'),
   test.witem('worklog:3', 'NEW-1', 'NEW', 'Unmapped Jira project', '15:00', '15:30'))))->>'inserted' as r \gset
select test.ok('SYNC importing again creates no duplicates', :'r' = '0' and test.nsug(test.j('e1')) = 4);
select (public.sync_jira_suggestions(test.j('e1'), 'site-1', public.org_today(), jsonb_build_array(
   test.witem('worklog:1', 'PAY-102', 'PAY', 'Implement payroll API', '10:00', '12:00'),
   test.witem('worklog:2', 'PAYX-7', 'PAYX', 'Second project', '13:00', '14:00'),
   test.witem('worklog:3', 'NEW-1', 'NEW', 'Unmapped Jira project', '15:00', '15:30'),
   test.aitem('activity:10005:' || public.org_today(), 'PAY-105', 'PAY', 'Close the month'))))->>'inserted' as r \gset
select test.ok('SYNC an ACTIVITY suggestion has no times and no duration (nothing is invented)',
  :'r' = '1' and (select start_time is null and end_time is null and suggested_duration_minutes is null and source_kind = 'activity' and activity_at is not null
                    and suggested_project_id = test.pid('U20A')
                  from public.timesheet_suggestions where user_id = test.j('e1') and external_event_id like 'activity:10005:%'));
select test.err('SYNC the database refuses a worklog without times', $$insert into public.timesheet_suggestions(user_id, provider, source_calendar_id, external_event_id, work_date, source_kind)
   values (test.j('e1'), 'jira', 'site-1', 'bad-1', public.org_today(), 'worklog')$$, 'times_chk|check constraint');
select test.err('SYNC the database refuses an activity that carries times', $$insert into public.timesheet_suggestions(user_id, provider, source_calendar_id, external_event_id, work_date, source_kind, start_time, end_time, suggested_duration_minutes)
   values (test.j('e1'), 'jira', 'site-1', 'bad-2', public.org_today(), 'activity', '09:00', '10:00', 60)$$, 'times_chk|check constraint');
select (public.sync_jira_suggestions(test.j('e1'), 'site-1', public.org_today() - 3, jsonb_build_array(
   test.witem('bad-end', 'PAY-1', 'PAY', 'End before start', '12:00', '11:00'),
   jsonb_build_object('external_id', 'bad-kind', 'kind', 'meeting', 'title', 'x'),
   test.witem('bad-key', 'not a key', 'PAY', 'Bad issue key', '09:00', '09:30'),
   jsonb_build_object('kind', 'worklog', 'title', 'no id'))))->>'inserted' as r \gset
select test.ok('SYNC invalid items are skipped, not stored', :'r' = '0');
select test.err('SYNC a list that is not a list is refused', $$select public.sync_jira_suggestions(test.j('e1'), 'site-1', public.org_today(), '{"a":1}'::jsonb)$$, 'Invalid suggestion list');
select test.err('SYNC a person without time tracking gets nothing', $$select public.sync_jira_suggestions(test.j('f1'), 'site-1', public.org_today(), '[]'::jsonb)$$, 'Not allowed');
select (public.sync_jira_suggestions(test.j('e3'), 'site-1', public.org_today(), jsonb_build_array(
   test.witem('worklog:1', 'PAY-102', 'PAY', 'Implement payroll API', '10:00', '12:00'))))->>'inserted' as r \gset
select test.ok('SYNC the same worklog id for ANOTHER person is a separate row', :'r' = '1' and test.nsug(test.j('e1')) = 5 and test.nsug(test.j('e3')) = 1);
reset role;

-- a worklog edited in Jira while it is still pending follows Jira
set role service_role;
select (public.sync_jira_suggestions(test.j('e1'), 'site-1', public.org_today(), jsonb_build_array(
   test.witem('worklog:1', 'PAY-102', 'PAY', 'Implement payroll API', '10:00', '12:30'),
   test.witem('worklog:2', 'PAYX-7', 'PAYX', 'Second project', '13:00', '14:00'),
   test.witem('worklog:3', 'NEW-1', 'NEW', 'Unmapped Jira project', '15:00', '15:30'),
   test.aitem('activity:10005:' || public.org_today(), 'PAY-105', 'PAY', 'Close the month'))))->>'updated' as r \gset
select test.ok('SYNC a pending worklog follows a change made in Jira', :'r' = '1'
  and (select end_time = '12:30' and suggested_duration_minutes = 150 from public.timesheet_suggestions where user_id = test.j('e1') and external_event_id = 'worklog:1' and source_calendar_id = 'site-1'));
reset role;

-- =====================================================================
-- E. Accept, edit, dismiss
-- =====================================================================
select test.login(test.j('e1')); set role authenticated;
select public.accept_timesheet_suggestion(
    (select id from public.timesheet_suggestions where user_id = auth.uid() and external_event_id = 'worklog:2'), test.pid('U20A'),
    'PAYX-7 - Second project', 'Jira worklog PAYX-7', '13:00', '14:00', 0, null) as eid \gset
select test.ok('ACCEPT a Jira worklog becomes ONE ordinary draft entry (nothing is submitted)',
  length(:'eid') = 36 and test.nent(test.j('e1')) = 1
  and (select status::text = 'draft' and start_time = '13:00' and end_time = '14:00' from public.time_entries where user_id = auth.uid() and work_date = public.org_today()));
select test.err('ACCEPT accepting it again does nothing',
  $$select public.accept_timesheet_suggestion((select id from public.timesheet_suggestions where user_id = auth.uid() and external_event_id = 'worklog:2'), test.pid('U20A'), 't', 'd', '13:00', '14:00', 0, null)$$, 'SUGGESTION_ACCEPTED');
select test.err('ACCEPT an activity needs times from the person (none are invented)',
  $$select public.accept_timesheet_suggestion((select id from public.timesheet_suggestions where user_id = auth.uid() and external_event_id like 'activity:10005:%'), test.pid('U20A'), 'PAY-105', 'd', null, null, 0, null)$$, 'end time must be later');
select test.err('ACCEPT a project the person is not assigned to is refused',
  $$select public.accept_timesheet_suggestion((select id from public.timesheet_suggestions where user_id = auth.uid() and external_event_id like 'activity:10005:%'), test.pid('U20B'), 'PAY-105', 'd', '16:00', '17:00', 0, null)$$, 'not assigned to this project');
select test.err('ACCEPT a worklog that overlaps an entry already on the timesheet is refused',
  $$select public.accept_timesheet_suggestion((select id from public.timesheet_suggestions where user_id = auth.uid() and external_event_id = 'worklog:1' and source_calendar_id = 'site-1'), test.pid('U20A'), 't', 'd', '13:30', '14:30', 0, null)$$, 'SUGGESTION_OVERLAP_ENTRY');
select public.accept_timesheet_suggestion((select id from public.timesheet_suggestions where user_id = auth.uid() and external_event_id like 'activity:10005:%'), test.pid('U20A'),
    'PAY-105 - Close the month', 'Closed the month in Jira', '16:00', '17:00', 0, null) as eid \gset
select test.ok('ACCEPT an activity with times confirmed by the person becomes a draft entry', length(:'eid') = 36 and test.nent(test.j('e1')) = 2);
select test.ok('DISMISS e1 dismisses one Jira suggestion (no entry is created)',
  public.dismiss_timesheet_suggestion((select id from public.timesheet_suggestions where user_id = auth.uid() and external_event_id = 'worklog:3')) = true and test.nent(test.j('e1')) = 2);
reset role; select test.logout();

-- Jira and Google at the same time: the overlapping hours are never counted twice
set role service_role;
select public.sync_timesheet_suggestions(test.j('e3'), 'google_calendar', 'emp3@gmail.test', public.org_today(), jsonb_build_array(
  jsonb_build_object('external_id', 'g-1', 'title', 'U20A - Planning', 'project_id', test.pid('U20A'), 'candidates', '[]'::jsonb, 'task', 'Planning',
                     'description', 'Meeting', 'start_time', '09:00', 'end_time', '10:00', 'response', 'accepted')));
reset role;
select test.login(test.j('e3')); set role authenticated;
select test.err('OVERLAP a Jira worklog 10:00-12:00 does not overlap the 09:00-10:00 meeting (touching is fine) but 09:30-11:00 would',
  $$select public.accept_timesheet_suggestion((select id from public.timesheet_suggestions where user_id = auth.uid() and external_event_id = 'worklog:1'), test.pid('U20A'), 'PAY-102', 'd', '09:30', '11:00', 0, null)$$, 'SUGGESTION_OVERLAP_SUGGESTION');
select public.accept_timesheet_suggestion((select id from public.timesheet_suggestions where user_id = auth.uid() and external_event_id = 'worklog:1'), test.pid('U20A'), 'PAY-102', 'd', '10:00', '12:00', 0, null) as eid \gset
select test.ok('OVERLAP … the person resolves it by editing the times, then it can be accepted', length(:'eid') = 36);
select public.accept_timesheet_suggestion((select id from public.timesheet_suggestions where user_id = auth.uid() and external_event_id = 'g-1'), test.pid('U20A'), 'Planning', 'd', '09:00', '10:00', 0, null) as eid \gset
select test.ok('OVERLAP … and the Google meeting can still be accepted, then no hour is counted twice',
  length(:'eid') = 36 and (select sum(extract(epoch from (end_time - start_time)) / 3600) from public.time_entries where user_id = auth.uid() and work_date = public.org_today()) = 3);
reset role; select test.logout();

-- approved leave
set session_replication_role = replica;
insert into public.leave_requests(id, user_id, type, start_date, end_date, half, days, reason, status)
values ('202000aa-0000-0000-0000-000000000001', test.j('e2'), 'annual', public.org_today(), public.org_today(), 'AM', 0.5, 'u20 leave', 'approved');
insert into public.leave_time_records(leave_request_id, user_id, work_date, leave_type, leave_session, leave_minutes, status)
values ('202000aa-0000-0000-0000-000000000001', test.j('e2'), public.org_today(), 'annual', 'AM', 240, 'active');
set session_replication_role = origin;
set role service_role;
select public.sync_jira_suggestions(test.j('e2'), 'site-1', public.org_today(), jsonb_build_array(
  test.witem('lv-1', 'HRM-1', 'HRM', 'Morning worklog', '10:00', '11:00'), test.witem('lv-2', 'HRM-2', 'HRM', 'Late worklog', '16:00', '17:00')));
reset role;
select test.login(test.j('e2')); set role authenticated;
select test.err('LEAVE a Jira worklog inside approved leave cannot be accepted',
  $$select public.accept_timesheet_suggestion((select id from public.timesheet_suggestions where user_id = auth.uid() and external_event_id = 'lv-1'), test.pid('U20B'), 'HRM-1', 'd', '10:00', '11:00', 0, null)$$, 'approved morning leave');
select test.ok('LEAVE … a worklog outside the leave can be accepted',
  public.accept_timesheet_suggestion((select id from public.timesheet_suggestions where user_id = auth.uid() and external_event_id = 'lv-2'), test.pid('U20B'), 'HRM-2', 'd', '16:00', '17:00', 0, null) is not null);
reset role; select test.logout();

-- =====================================================================
-- F. Jira changes after the person decided: recorded, never applied
-- =====================================================================
set role service_role;
select (public.sync_jira_suggestions(test.j('e1'), 'site-1', public.org_today(), jsonb_build_array(
   test.witem('worklog:2', 'PAYX-7', 'PAYX', 'Second project', '13:00', '15:00'),
   test.witem('worklog:3', 'NEW-1', 'NEW', 'Unmapped Jira project', '15:00', '15:30'),
   test.aitem('activity:10005:' || public.org_today(), 'PAY-105', 'PAY', 'Close the month'))))->>'recorded_changes' as r \gset
reset role;
select test.ok('JIRA an accepted worklog whose length changed in Jira is only RECORDED; the timesheet entry keeps its times',
  :'r' = '1'
  and (select source_change->>'kind' = 'changed' and status = 'accepted' from public.timesheet_suggestions where user_id = test.j('e1') and external_event_id = 'worklog:2')
  and (select end_time = '14:00' from public.time_entries where user_id = test.j('e1') and work_date = public.org_today() and task like 'PAYX-7%'));
select test.ok('JIRA a pending worklog that is no longer returned by Jira is withdrawn',
  (select status = 'withdrawn' from public.timesheet_suggestions where user_id = test.j('e1') and external_event_id = 'worklog:1' and source_calendar_id = 'site-1'));
select test.ok('JIRA a dismissed worklog stays dismissed when Jira returns it again', test.sstat(test.j('e1'), 'worklog:3') = 'dismissed');
select test.ok('JIRA the confirmed timesheet entries are untouched', (select count(*) from public.time_entries where user_id = test.j('e1') and work_date = public.org_today()) = 2);
-- an accepted worklog that is deleted in Jira is only recorded
set role service_role;
select public.sync_jira_suggestions(test.j('e3'), 'site-1', public.org_today(), '[]'::jsonb);
reset role;
select test.ok('JIRA an ACCEPTED worklog deleted in Jira is only recorded; the entry stays',
  (select status = 'accepted' and source_change->>'kind' = 'cancelled' from public.timesheet_suggestions where user_id = test.j('e3') and external_event_id = 'worklog:1'));
set role service_role;
select public.sync_jira_suggestions(test.j('e2'), 'site-1', public.org_today(), '[]'::jsonb);
reset role;
select test.ok('JIRA the e2 pending items were handled (accepted stays accepted; the unreviewed morning worklog is withdrawn)',
  test.sstat(test.j('e2'), 'lv-1') = 'withdrawn' and test.sstat(test.j('e2'), 'lv-2') = 'accepted');
select test.login(test.j('e2')); set role authenticated;
select test.err('JIRA a withdrawn Jira suggestion cannot be accepted and says so',
  $$select public.accept_timesheet_suggestion((select id from public.timesheet_suggestions where user_id = auth.uid() and external_event_id = 'lv-1'), test.pid('U20B'), 'x', 'd', '12:00', '13:00', 0, null)$$, 'no longer in Jira');
select test.ok('RLS e2 sees only their own suggestions', not exists (select 1 from public.timesheet_suggestions where user_id <> auth.uid()));
reset role; select test.logout();
select test.login(test.j('d1')); set role authenticated;
select test.ok('RLS a project manager sees no employee suggestions', (select count(*) from public.timesheet_suggestions) = 0);
reset role; select test.logout();

-- =====================================================================
-- G. Switching the Jira site or account, disconnecting, audit
-- =====================================================================
set role service_role;
select public.sync_jira_suggestions(test.j('e1'), 'site-2', public.org_today() - 1, jsonb_build_array(test.witem('old-1', 'OLD-1', 'OLD', 'Yesterday', '09:00', '10:00')));
select public.integration_connection_save(test.j('e1'), 'jira', 'emp1@corp.test', 'acc-e1', 'read:jira-work', 'v1.access.e1b', null, now() + interval '1 hour',
  '[{"id":"site-1","name":"Corp","url":"https://corp.atlassian.net"},{"id":"site-2","name":"Lab","url":"https://lab.atlassian.net"}]'::jsonb);
reset role;
select test.ok('RECONNECT the same account keeps the chosen site and the stored refresh token when none is sent again',
  (select site_id = 'site-2' from public.calendar_connections where user_id = test.j('e1') and provider = 'jira')
  and (select encrypted_refresh_token from public.calendar_tokens_get(test.j('e1'), 'jira')) = 'v1.refresh.e1'
  and test.sstat(test.j('e1'), 'old-1') = 'pending');
set role service_role;
select public.integration_connection_save(test.j('e1'), 'jira', 'other@corp.test', 'acc-OTHER', 'read:jira-work', 'a', 'r', now() + interval '1 hour',
  '[{"id":"site-1","name":"Corp","url":"https://corp.atlassian.net"},{"id":"site-2","name":"Lab","url":"https://lab.atlassian.net"}]'::jsonb);
reset role;
select test.ok('RECONNECT another Atlassian account withdraws the unreviewed suggestions of the old one and asks for a site again',
  test.sstat(test.j('e1'), 'old-1') = 'withdrawn' and (select site_id is null from public.calendar_connections where user_id = test.j('e1') and provider = 'jira'));

set role service_role;
select public.calendar_connection_mark(test.j('e2'), 'jira', 'revoked');
reset role;
select test.ok('REVOKED the stored tokens are wiped and the person is asked to reconnect',
  (select connection_status = 'needs_reconnect' and status_detail = 'revoked' from public.calendar_connections where user_id = test.j('e2') and provider = 'jira')
  and (select encrypted_access_token is null and encrypted_refresh_token is null from public.calendar_connection_secrets s join public.calendar_connections c on c.id = s.connection_id where c.user_id = test.j('e2') and c.provider = 'jira'));

select count(*) as acc_before from public.timesheet_suggestions where user_id = test.j('e1') and status = 'accepted' \gset
select count(*) as ent_before from public.time_entries where user_id = test.j('e1') \gset
set role service_role;
select public.integration_connection_remove(test.j('e1'), 'jira') as r \gset
reset role;
select test.ok('DISCONNECT removes the Jira connection and its credentials', :'r' = 't'
  and not exists (select 1 from public.calendar_connections where user_id = test.j('e1') and provider = 'jira')
  and not exists (select 1 from public.calendar_connection_secrets s where not exists (select 1 from public.calendar_connections c where c.id = s.connection_id)));
select test.ok('DISCONNECT keeps the Google connection of the same person', exists (select 1 from public.calendar_connections where user_id = test.j('e1') and provider = 'google_calendar'));
select test.ok('DISCONNECT removes unreviewed and dismissed Jira suggestions but keeps accepted ones and all timesheet entries',
  not exists (select 1 from public.timesheet_suggestions where user_id = test.j('e1') and provider = 'jira' and status <> 'accepted')
  and (select count(*) from public.timesheet_suggestions where user_id = test.j('e1') and provider = 'jira' and status = 'accepted') = :acc_before
  and (select count(*) from public.time_entries where user_id = test.j('e1')) = :ent_before);
set role service_role;
select test.ok('DISCONNECT again reports nothing to do', public.integration_connection_remove(test.j('e1'), 'jira') = false);
reset role;
select test.ok('AUDIT connecting, mapping, accepting and disconnecting are in the audit log (without any token)',
  exists (select 1 from public.audit_logs where action = 'Jira connected')
  and exists (select 1 from public.audit_logs where action = 'Jira project mapped')
  and exists (select 1 from public.audit_logs where action = 'Jira suggestion accepted')
  and exists (select 1 from public.audit_logs where action = 'Jira disconnected')
  and not exists (select 1 from public.audit_logs where detail ~* 'v1\.(access|refresh)'));

-- a mapping can be removed by the person who manages the project; removing the project removes its mappings
select test.login(test.j('d1')); set role authenticated;
select public.remove_jira_project_mapping((select id from public.jira_project_mappings where jira_project_key = 'PAYX' and site_id = 'site-1')) as r \gset
select test.ok('MAP the PM removes a mapping of their own project', :'r' = 't' and not exists (select 1 from public.jira_project_mappings where jira_project_key = 'PAYX'));
reset role; select test.logout();

-- ----- clean up ------------------------------------------------------------------
delete from public.time_entries where user_id::text like '20200000-%';
update public.org_settings o set allowed_email_domain = s.allowed_email_domain from u20_org s where o.id;

\o
\echo ===== UPDATE 0020 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more UPDATE 0020 tests failed.';
  end if;
end $$;
