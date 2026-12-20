-- LOCAL TEST ONLY: a throwaway PostgreSQL / PGlite database with all migrations and test helpers.
-- Provider rows here are fixtures, not real Google / Jira API evidence.
do $guard$ begin
  if to_regclass('test.results') is null
     or exists (select 1 from pg_roles where rolname in ('supabase_admin','supabase_auth_admin')) then
    raise exception 'Run only on the temporary local test database.';
  end if;
end $guard$;
truncate test.results;
grant usage on schema test to service_role;
grant insert,select on test.results to service_role;
grant usage on sequence test.results_n_seq to service_role;
grant execute on function test.err(text,text,text) to service_role;
select test.logout();
create temp table u26_org as select allowed_email_domain from public.org_settings where id;
update public.org_settings set allowed_email_domain = null where id;
create or replace function test.u26(p text) returns uuid language sql immutable as $$
  select ('26000000-0000-0000-0000-0000000000' || p)::uuid $$;
insert into auth.users(id,email,raw_user_meta_data) values
  (test.u26('c1'),'hr@u26.test','{"full_name":"U26 CHRO"}'),
  (test.u26('b1'),'manager@u26.test','{"full_name":"U26 Manager"}'),
  (test.u26('d1'),'pm@u26.test','{"full_name":"U26 PM"}'),
  (test.u26('e1'),'one@u26.test','{"full_name":"U26 One"}'),
  (test.u26('e2'),'two@u26.test','{"full_name":"U26 Two"}');
select public.operator_set_role(test.u26('c1'),'chro',null,'u26');
select public.operator_set_role(test.u26('b1'),'manager',test.u26('c1'),'u26');
select public.operator_set_role(test.u26('d1'),'pm',test.u26('b1'),'u26');
select public.operator_set_role(test.u26('e1'),'employee',test.u26('b1'),'u26');
select public.operator_set_role(test.u26('e2'),'employee',test.u26('b1'),'u26');
update public.profiles set active=true, emp_no='U26-'||right(id::text,2) where id::text like '26000000-%';
create or replace function test.p26() returns uuid language sql stable security definer as $$
  select id from public.projects where code='PAY26' $$;
create or replace function test.s26(ext text) returns uuid language sql stable security definer as $$
  select id from public.timesheet_suggestions where user_id=test.u26('e1') and external_event_id=ext $$;
create or replace function test.i26(ext text, s text, e text) returns jsonb language sql stable as $$
  select jsonb_build_object('external_id',ext,'title','PAY26 - '||ext,'project_id',test.p26(),
    'candidates','[]'::jsonb,'task',ext,'description','Reviewed work: '||ext,
    'start_time',s,'end_time',e,'response','accepted') $$;
grant execute on function test.u26(text), test.p26(), test.s26(text), test.i26(text,text,text) to authenticated,service_role;
select test.login(test.u26('d1')); set role authenticated;
insert into public.projects(code,name,pm_id) values ('PAY26','Payroll review fixture',auth.uid());
select public.assign_project_member(test.p26(),test.u26('e1'));
select public.assign_project_member(test.p26(),test.u26('e2'));
reset role; select test.logout();
set role service_role;
select public.calendar_connection_save(test.u26('e1'),'google_calendar','one@u26.test','sub-one','','a1','r1',now()+interval '1 hour');
select public.calendar_connection_save(test.u26('e2'),'google_calendar','two@u26.test','sub-two','','a2','r2',now()+interval '1 hour');
select public.sync_timesheet_suggestions(test.u26('e1'),'google_calendar','one@u26.test',public.org_today(),
  jsonb_build_array(test.i26('Planning','09:00','10:30'),test.i26('Dismiss me','11:00','12:00')));
reset role;
select test.login(test.u26('e1')); set role authenticated;
select test.ok('90-minute suggestion preserves source times and matched project',
  (select suggested_duration_minutes=90 and start_time='09:00' and end_time='10:30' and suggested_project_id=test.p26()
   from public.timesheet_suggestions where id=test.s26('Planning')));
select public.accept_timesheet_suggestion(test.s26('Planning'),test.p26(),'Planning','Planning work reviewed by employee','09:00','10:30',0,null);
select test.ok('Accept creates an ordinary 90-minute draft before explicit submission',
  (select status='draft' and start_time='09:00' and end_time='10:30' from public.time_entries where user_id=auth.uid())
  and (select status='draft' from public.daily_timesheets where user_id=auth.uid()));
select test.err('Accepting twice never creates a second entry',
  $$select public.accept_timesheet_suggestion(test.s26('Planning'),test.p26(),'Planning','Reviewed','09:00','10:30',0,null)$$,'already accepted');
select public.dismiss_timesheet_suggestion(test.s26('Dismiss me'));
reset role; select test.logout();
select test.login(test.u26('b1')); set role authenticated;
select test.ok('Manager cannot see raw suggestions or private account rows',
  not exists(select 1 from public.timesheet_suggestions where user_id=test.u26('e1'))
  and not exists(select 1 from public.calendar_connections where user_id=test.u26('e1')));
reset role; select test.logout();
set role service_role;
select public.sync_timesheet_suggestions(test.u26('e1'),'google_calendar','one@u26.test',public.org_today(),
  jsonb_build_array(test.i26('Planning','09:30','11:00'),test.i26('Dismiss me','11:00','12:00'),test.i26('Edit me','13:00','14:00'),test.i26('Clash','10:00','10:45')));
reset role;
select test.ok('Source change records warning and preserves the accepted 09:00–10:30 entry',
  (select source_change->>'kind'='changed' and source_change->>'start'='09:30' from public.timesheet_suggestions where id=test.s26('Planning'))
  and (select start_time='09:00' and end_time='10:30' from public.time_entries where user_id=test.u26('e1')));
select test.ok('Dismissed item does not return after source re-import',
  (select status='dismissed' from public.timesheet_suggestions where id=test.s26('Dismiss me')));
select test.login(test.u26('e1')); set role authenticated;
select test.err('Overlapping suggestion cannot become worked time',
  $$select public.accept_timesheet_suggestion(test.s26('Clash'),test.p26(),'Clash','Reviewed','10:00','10:45',0,null)$$,'overlaps a timesheet entry');
select public.dismiss_timesheet_suggestion(test.s26('Clash'));
select public.accept_timesheet_suggestion(test.s26('Edit me'),test.p26(),'Corrected task','Actual completed work after review','14:00','14:45',0,null);
select test.ok('Edit saves employee description and actual interval as an ordinary draft',
  exists(select 1 from public.time_entries where user_id=auth.uid() and task='Corrected task' and description='Actual completed work after review'
    and start_time='14:00' and end_time='14:45' and status='draft'));
select public.submit_timesheet_day(public.org_today());
select test.ok('Explicit submission follows the normal route and produces one pending day',
  (select status='submitted' and approval_route is not null from public.daily_timesheets where user_id=auth.uid()));
reset role; select test.logout();
set role service_role;
select public.sync_timesheet_suggestions(test.u26('e1'),'google_calendar','one@u26.test',public.org_today(),
  jsonb_build_array(test.i26('Dismiss me','11:00','12:00'),test.i26('Late','16:00','16:30')));
reset role;
select test.ok('Cancelled accepted source is recorded without deleting worked time',
  (select source_change->>'kind'='cancelled' from public.timesheet_suggestions where id=test.s26('Planning'))
  and (select count(*)=2 from public.time_entries where user_id=test.u26('e1')));
select test.login(test.u26('e1')); set role authenticated;
select test.err('Submitted editing window cannot silently submit a newly accepted suggestion',
  $$select public.accept_timesheet_suggestion(test.s26('Late'),test.p26(),'Late','Reviewed late work','16:00','16:30',0,null)$$,'SUGGESTION_DRAFT_REQUIRED');
select test.ok('Blocked acceptance leaves the original submitted day and its two entries intact',
  (select count(*)=2 from public.time_entries where user_id=auth.uid())
  and (select status='submitted' from public.daily_timesheets where user_id=auth.uid()));
reset role; select test.logout();
set role service_role;
select public.calendar_connection_remove(test.u26('e1'),'google_calendar');
reset role;
select test.ok('Disconnect removes unaccepted suggestions and credentials but retains accepted entries',
  not exists(select 1 from public.timesheet_suggestions where user_id=test.u26('e1') and status<>'accepted')
  and not exists(select 1 from public.calendar_connections where user_id=test.u26('e1'))
  and (select count(*)=2 from public.time_entries where user_id=test.u26('e1')));
select test.ok('E2 connection survives E1 disconnect',exists(select 1 from public.calendar_connections where user_id=test.u26('e2') and connection_status='active'));
set role service_role;
select test.err('An import finishing after disconnect cannot restore Google suggestions',
  $$select public.sync_timesheet_suggestions(test.u26('e1'),'google_calendar','one@u26.test',public.org_today(),jsonb_build_array(test.i26('Stale','17:00','17:30')))$$,'SUGGESTION_CONNECTION_CHANGED');
select test.err('An import finishing after disconnect cannot restore Jira suggestions',
  $$select public.sync_jira_suggestions(test.u26('e1'),'old-site',public.org_today(),'[]'::jsonb)$$,'SUGGESTION_CONNECTION_CHANGED');
reset role;
select test.ok('No pending Google rows reappear after a late import',not exists(select 1 from public.timesheet_suggestions where user_id=test.u26('e1') and status='pending'));
select test.ok('0025 anonymous restrictions and server-only imports remain enforced',
  not has_function_privilege('anon','public.accept_timesheet_suggestion(uuid,uuid,text,text,time,time,int,text)','execute')
  and not has_function_privilege('authenticated','public.sync_timesheet_suggestions(uuid,text,text,date,jsonb)','execute')
  and has_function_privilege('service_role','public.sync_timesheet_suggestions(uuid,text,text,date,jsonb)','execute'));
update public.org_settings o set allowed_email_domain=s.allowed_email_domain from u26_org s where o.id;
select * from test.results order by n;
do $$ begin
  if exists(select 1 from test.results where not pass) then raise exception 'One or more UPDATE 0026 tests failed.'; end if;
end $$;
