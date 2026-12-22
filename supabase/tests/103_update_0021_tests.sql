-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0021: Atlassian personal data reporting support (listing accounts, refresh, erase, audit, privileges).
-- Runs on a database with every migration applied (0001 … 0021). Uses its own accounts (prefix 2100…).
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
create or replace function test.k(p text) returns uuid language sql immutable as $$ select ('21000000-0000-0000-0000-0000000000' || p)::uuid $$;

create temp table u21_org as select allowed_email_domain from public.org_settings where id;
update public.org_settings set allowed_email_domain = null where id;
insert into auth.users(id, email, raw_user_meta_data) values
 (test.k('b1'), 'mgr@u21.test', '{"full_name":"U21 Manager"}'),
 (test.k('e1'), 'emp1@u21.test', '{"full_name":"U21 One"}'),
 (test.k('e2'), 'emp2@u21.test', '{"full_name":"U21 Two"}'),
 (test.k('e3'), 'emp3@u21.test', '{"full_name":"U21 Three"}')
on conflict (id) do nothing;
select public.operator_set_role(test.k('b1'), 'manager', null, 'u21');
select public.operator_set_role(test.k('e1'), 'employee', test.k('b1'), 'u21');
select public.operator_set_role(test.k('e2'), 'employee', test.k('b1'), 'u21');
select public.operator_set_role(test.k('e3'), 'employee', test.k('b1'), 'u21');
update public.profiles set active = true, emp_no = 'U21-' || right(id::text, 2) where id::text like '21000000-%';

-- ----- privileges -------------------------------------------------------------------
select test.ok('PRIV browsers (anon / signed-in) cannot call the privacy functions; the service role can',
  not exists (select 1 from unnest(array['public.jira_privacy_accounts()', 'public.jira_personal_data_refreshed(uuid,text)', 'public.jira_privacy_audit(text,text)']) f
    where has_function_privilege('anon', f, 'execute') or has_function_privilege('authenticated', f, 'execute') or not has_function_privilege('service_role', f, 'execute')));

-- ----- data ------------------------------------------------------------------------
set role service_role;
select public.integration_connection_save(test.k('e1'), 'jira', 'One@Corp.test', 'acc-21-1', 'read:jira-work', 'v1.a.1', 'v1.r.1', now() + interval '1 hour', '[{"id":"s1","name":"Corp","url":"https://corp.atlassian.net"}]'::jsonb);
select public.integration_connection_save(test.k('e2'), 'jira', 'two@corp.test', 'acc-21-2', 'read:jira-work', 'v1.a.2', 'v1.r.2', now() + interval '1 hour', '[{"id":"s1","name":"Corp","url":"https://corp.atlassian.net"}]'::jsonb);
select public.calendar_connection_save(test.k('e3'), 'google_calendar', 'three@corp.test', 'g-sub-3', 'calendar.readonly', 'v1.a.3', 'v1.r.3', now() + interval '1 hour');
reset role;

set role service_role;
select test.ok('LIST only Jira accounts are listed (not Google), each with a retrieval time',
  (select count(*) = 2 and bool_and(account_id like 'acc-21-%' and refreshed_at is not null) from public.jira_privacy_accounts() where user_id::text like '21000000-%'));
select test.ok('LIST a new connection gets a retrieval time of about now',
  (select refreshed_at > now() - interval '5 minutes' from public.jira_privacy_accounts() where user_id = test.k('e1')));
reset role;

-- make e1's stored data old, then refresh it
update public.calendar_connections set personal_data_refreshed_at = now() - interval '30 days' where user_id = test.k('e1') and provider = 'jira';
set role service_role;
select test.ok('REFRESH an old retrieval time is reported as old', (select refreshed_at < now() - interval '29 days' from public.jira_privacy_accounts() where user_id = test.k('e1')));
select test.ok('REFRESH returns true for a connected person', public.jira_personal_data_refreshed(test.k('e1'), '  New.Name@Corp.TEST ') is true);
select test.ok('REFRESH stores the new e-mail in lower case and a new retrieval time',
  (select c.connected_account_email = 'new.name@corp.test' and c.personal_data_refreshed_at > now() - interval '5 minutes' from public.calendar_connections c where c.user_id = test.k('e1') and c.provider = 'jira'));
select test.ok('REFRESH an empty e-mail keeps the stored one (only the time moves)',
  public.jira_personal_data_refreshed(test.k('e2'), '') is true and (select connected_account_email = 'two@corp.test' from public.calendar_connections where user_id = test.k('e2') and provider = 'jira'));
select test.ok('REFRESH a person without a Jira connection returns false', public.jira_personal_data_refreshed(test.k('e3'), 'x@y.test') is false);
select test.ok('REFRESH never touches the Google connection', (select connected_account_email = 'three@corp.test' from public.calendar_connections where user_id = test.k('e3') and provider = 'google_calendar'));
reset role;

-- ----- erase (a closed account) ------------------------------------------------------------
insert into public.timesheet_suggestions(user_id, provider, source_calendar_id, external_event_id, event_title, work_date, start_time, end_time, suggested_duration_minutes, status, source_kind)
values (test.k('e2'), 'jira', 's1', 'worklog:p1', 'Pending', current_date, '09:00', '10:00', 60, 'pending', 'worklog'),
       (test.k('e2'), 'jira', 's1', 'worklog:a1', 'Accepted', current_date, '11:00', '12:00', 60, 'accepted', 'worklog');
set role service_role;
select test.ok('ERASE removes the Jira connection and returns true', public.integration_connection_remove(test.k('e2'), 'jira') is true);
select test.ok('ERASE no stored credential or account id of that person remains',
  not exists (select 1 from public.calendar_connections where user_id = test.k('e2') and provider = 'jira')
  and not exists (select 1 from public.calendar_connection_secrets s where s.connection_id not in (select id from public.calendar_connections)));
select test.ok('ERASE unaccepted suggestions are deleted, the accepted record stays',
  (select count(*) = 1 and bool_and(status = 'accepted') from public.timesheet_suggestions where user_id = test.k('e2') and provider = 'jira'));
select test.ok('ERASE the person is no longer listed for reporting', not exists (select 1 from public.jira_privacy_accounts() where user_id = test.k('e2')));
select test.ok('ERASE the other person is untouched', exists (select 1 from public.jira_privacy_accounts() where user_id = test.k('e1')));

-- ----- audit ------------------------------------------------------------------------------
select public.jira_privacy_audit('Jira personal data erased', 'closed account erased');
select test.err('AUDIT other actions are refused', $$select public.jira_privacy_audit('Something else', 'x')$$, 'Invalid action');
reset role;
select test.ok('AUDIT the entry was written without any person',
  exists (select 1 from public.audit_logs where action = 'Jira personal data erased' and actor_name = 'Atlassian privacy report' and actor_id is null and detail = 'closed account erased'));

-- ----- clean up -----------------------------------------------------------------------------
delete from public.timesheet_suggestions where user_id::text like '21000000-%';
delete from public.calendar_connections where user_id::text like '21000000-%';
update public.org_settings o set allowed_email_domain = s.allowed_email_domain from u21_org s where o.id;

\o
\echo ===== UPDATE 0021 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more UPDATE 0021 tests failed.';
  end if;
end $$;
