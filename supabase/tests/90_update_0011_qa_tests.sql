-- Disposable PostgreSQL only. Run through the local test runner.
do $$
begin
  if to_regclass('test.results') is null or current_database() !~ '^stl_test_[0-9]+_[0-9]+(_fresh10)?$'
     or exists (select 1 from pg_roles where rolname in ('supabase_admin','supabase_auth_admin')) then
    raise exception 'Run in the local disposable test runner.';
  end if;
end $$;

\o /dev/null
truncate test.results;
select test.logout();
update public.org_settings set allowed_email_domain = null, work_days = array[1,2,3,4,5], timesheet_backdate_days = 5 where id;
update public.leave_policies set days_per_year = 20 where type = 'annual';
insert into auth.users(id, email, raw_user_meta_data) values
 ('11000000-0000-0000-0000-000000000011','stl11-mgr@example.test','{"full_name":"Supervisor 11"}'),
 ('11000000-0000-0000-0000-000000000012','stl11-employee@example.test','{"full_name":"Employee 11"}'),
 ('11000000-0000-0000-0000-000000000013','stl11-disabled@example.test','{"full_name":"Employee 11"}'),
 ('11000000-0000-0000-0000-000000000014','stl11-peer@example.test','{"full_name":"Employee 11"}');
update public.profiles set role = 'manager' where id = '11000000-0000-0000-0000-000000000011';
update public.profiles set manager_id = '11000000-0000-0000-0000-000000000011', tracks_time = id <> '11000000-0000-0000-0000-000000000013'
  where id in ('11000000-0000-0000-0000-000000000012','11000000-0000-0000-0000-000000000013','11000000-0000-0000-0000-000000000014');
insert into public.projects(id, code, name) values ('11000000-0000-0000-0000-000000000021','QA11','QA project');
insert into public.project_members(project_id, employee_id)
  select '11000000-0000-0000-0000-000000000021', id from public.profiles where id::text like '11000000-0000-0000-0000-00000000001%' and role = 'employee';

create function test.qa_day(offset_days int) returns date language sql stable as $$
  select public.org_today() + 8 - extract(isodow from public.org_today())::int + offset_days
$$;
create function test.qa_entry(p_task text, p_description text, p_break int) returns void language sql as $$
  insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min)
  values (auth.uid(), public.org_today(), '11000000-0000-0000-0000-000000000021', p_task, p_description, '08:00', '19:00', p_break)
$$;
create function test.qa_leave(p_start date, p_end date, p_half text, p_reason text) returns void language sql as $$
  insert into public.leave_requests(user_id, type, start_date, end_date, half, reason, status)
  values (auth.uid(), 'annual', p_start, p_end, p_half, p_reason, 'pending')
$$;
create function test.qa_lv() returns uuid language sql stable as $$
  select id from public.leave_requests
  where user_id='11000000-0000-0000-0000-000000000012' and start_date=test.qa_day(5)
$$;
grant execute on function test.qa_lv(), test.qa_day(int),test.qa_entry(text,text,int),test.qa_leave(date,date,text,text) to authenticated;

select test.login('11000000-0000-0000-0000-000000000013');
set role authenticated;
select test.err('Tracking disabled blocks normal time entries', $$select test.qa_entry('Task','Work',0)$$, 'tracking is not switched');
select test.noerr('Tracking disabled employee can still submit leave', $$select test.qa_leave(test.qa_day(1),test.qa_day(1),'AM','QA')$$);
reset role;

select test.login('11000000-0000-0000-0000-000000000014');
set role authenticated;
select test.noerr('Another same-name employee can submit leave', $$select test.qa_leave(test.qa_day(1),test.qa_day(1),'none','QA')$$);
reset role;

select test.login('11000000-0000-0000-0000-000000000012');
set role authenticated;
select test.ok('Employee can read their assigned approver, while peer profiles are private',
  exists(select 1 from public.profiles where id='11000000-0000-0000-0000-000000000011')
  and not exists(select 1 from public.profiles where id='11000000-0000-0000-0000-000000000014'));
select test.ok('Clashes count two people with the same name',
   (public.team_leave_clash(test.qa_day(1),test.qa_day(1),'AM')->>'affected')::int = 2);
select test.ok('Clash is scoped to selected session',
   (public.team_leave_clash(test.qa_day(1),test.qa_day(1),'PM')->>'affected')::int = 1);
select test.err('Default Saturday is non-working', $$select test.qa_leave(test.qa_day(5),test.qa_day(5),'none','QA')$$,'no scheduled working time');
select test.err('Leave rejects a whitespace-only reason', $$select test.qa_leave(test.qa_day(1),test.qa_day(1),'none',E'\t\n')$$,'enter a reason');
select test.err('Leave rejects a reason over 1000 characters', $$select test.qa_leave(test.qa_day(1),test.qa_day(1),'none',repeat('x',1001))$$,'at most 1000');
select test.err('Work rejects a task over 200 characters', $$select test.qa_entry(repeat('x',201),'Work',0)$$,'at most 200');
select test.err('Work rejects a description over 1000 characters', $$select test.qa_entry('Task',repeat('x',1001),0)$$,'at most 1000');
select test.err('Work rejects a break over 600 minutes', $$select test.qa_entry('Task','Work',601)$$,'at most 600');
select test.err('Work rejects whitespace-only task', $$select test.qa_entry(E'\t','Work',0)$$,'required');
select test.noerr('Employee enters work with zero break', $$select test.qa_entry('Task','Work',0)$$);
select test.noerr('Employee submits work', $$select public.submit_timesheet_day()$$);
select coalesce((select review_revision from public.daily_timesheets where user_id = auth.uid() and work_date = public.org_today()), gen_random_uuid()) as old_ts_revision \gset
select test.noerr('Employee edits submitted work inside window',
 $$update public.time_entries set task = 'Changed task' where user_id = auth.uid() and work_date = public.org_today()$$);
reset role;
select test.logout();

insert into public.employee_work_schedules
 (user_id,effective_from,work_days,day_start_min,break_start_min,break_end_min,day_end_min)
values ('11000000-0000-0000-0000-000000000012', test.qa_day(0), array[2,3,4,5,6], 540,540,720,1020);

select test.login('11000000-0000-0000-0000-000000000012');
set role authenticated;
select test.err('Custom Monday is non-working', $$select test.qa_leave(test.qa_day(0),test.qa_day(0),'none','QA')$$,'no scheduled working time');
select test.err('Zero-minute AM session is rejected', $$select test.qa_leave(test.qa_day(5),test.qa_day(5),'AM','QA')$$,'no scheduled working time');
select test.noerr('Custom Saturday full-day request succeeds',
 $$select test.qa_leave(test.qa_day(5),test.qa_day(5),'none','QA')$$);
select coalesce((select review_revision from public.leave_requests where id = test.qa_lv()), gen_random_uuid()) as old_lv_revision \gset
select test.noerr('Editing the reason changes the version', $$update public.leave_requests set reason='Updated QA' where id=test.qa_lv()$$);
select test.ok('Preview uses custom Saturday', (select requested = 1 from public.preview_leave('annual',test.qa_day(5),test.qa_day(5),'none',test.qa_lv())));
select test.ok('Preview returns the selected future year', (select leave_year = 2090 from public.preview_leave('annual',date '2090-06-01',date '2090-06-07','none',null)));
reset role;

select test.login('11000000-0000-0000-0000-000000000011');
set role authenticated;
select test.err('Leave requires a revision', $$select public.decide_leave(test.qa_lv(),'approved','',null)$$,'refresh');
select test.err('Leave rejects a stale revision', format($$select public.decide_leave(test.qa_lv(),'approved','',%L)$$, :'old_lv_revision'),'refresh');
select test.err('Leave rejects overlong decision note', $$select public.decide_leave(test.qa_lv(),'approved',repeat('x',501),null)$$,'at most 500');
select test.noerr('Leave approves the reviewed revision', $$select public.decide_leave(id,'approved','',review_revision) from public.leave_requests where id=test.qa_lv()$$);
select test.err('Timesheet requires a revision', $$select public.decide_timesheet_day('11000000-0000-0000-0000-000000000012',public.org_today(),'approved','',null)$$,'refresh');
select test.err('Timesheet rejects a stale revision',
 format($$select public.decide_timesheet_day('11000000-0000-0000-0000-000000000012',public.org_today(),'approved','',%L)$$, :'old_ts_revision'),'refresh');
select test.ok('Review snapshot contains the actual entry and revision',
 (select entries->0->>'task' = 'Changed task' and review_revision is not null
  from public.timesheet_review_content(array[(select id from public.daily_timesheets where user_id='11000000-0000-0000-0000-000000000012' and work_date=public.org_today())])));
select test.ok('A manager sees availability for tracking-disabled reports',
 exists(select 1 from public.team_availability(test.qa_day(1)) where user_id='11000000-0000-0000-0000-000000000013'));
select test.noerr('Timesheet approves the reviewed revision',
 $$select public.decide_timesheet_day(user_id,work_date,'approved','',review_revision) from public.daily_timesheets where user_id='11000000-0000-0000-0000-000000000012' and work_date=public.org_today()$$);
reset role;
select test.logout();

select test.ok('Approved Saturday has persisted absence minutes and schedule',
 (select leave_minutes=300 and approved_schedule is not null from public.leave_time_records where leave_request_id=test.qa_lv()));
insert into public.holidays(holiday_date,name) values (test.qa_day(5),'Synthetic holiday 11') on conflict (holiday_date) do nothing;
select test.ok('Approved days survive added holiday',
 (select used=1 from public._leave_balance('11000000-0000-0000-0000-000000000012',extract(year from test.qa_day(5))::int) where type='annual'));
select test.ok('Only revision-required approval signatures remain',
 to_regprocedure('public.decide_leave(uuid,text,text,jsonb)') is null and
 to_regprocedure('public.decide_timesheet_day(uuid,date,text,text)') is null and
 not has_function_privilege('anon','public.decide_leave(uuid,text,text,uuid)','execute'));
select test.err('Database rejects blank project name', $$insert into public.projects(code,name) values('QAERR',' ')$$,'project name');
select test.err('Database rejects reversed project dates', $$insert into public.projects(code,name,start_date,deadline) values('QAERR','Name','2028-02-02','2028-02-01')$$,'valid project dates');
select test.err('Database rejects blank organisation name', $$update public.org_settings set org_name=' ' where id$$,'organisation name');

-- Work existed before leave was approved. The approval creates a real conflict.
insert into public.employee_work_schedules
  (user_id,effective_from,work_days,day_start_min,break_start_min,break_end_min,day_end_min)
values ('11000000-0000-0000-0000-000000000014',public.org_today(),array[1,2,3,4,5,6,7],480,720,780,1020);
select test.login('11000000-0000-0000-0000-000000000014');
set role authenticated;
select test.noerr('Employee books two separate sessions today',
  $$select test.qa_leave(public.org_today(),public.org_today(),'AM','QA AM'),
           test.qa_leave(public.org_today(),public.org_today(),'PM','QA PM')$$);
select test.noerr('Employee submits work while the leave is pending',
  $$select test.qa_entry('Test conflict','Before leave approval',0), public.submit_timesheet_day()$$);
reset role;

select test.login('11000000-0000-0000-0000-000000000011');
set role authenticated;
select test.noerr('Manager approves the two sessions', $$select public.decide_leave(id,'approved','',review_revision)
  from public.leave_requests where user_id='11000000-0000-0000-0000-000000000014' and start_date=public.org_today()$$);
select test.ok('Two approved sessions show full unavailability', (select full_leave and am_leave and pm_leave and available_minutes=0
  from public.team_availability(public.org_today()) where user_id='11000000-0000-0000-0000-000000000014'));
select test.err('Open overlaps block approving work', $$select public.decide_timesheet_day(user_id,work_date,'approved','',review_revision)
  from public.daily_timesheets where user_id='11000000-0000-0000-0000-000000000014' and work_date=public.org_today()$$,'resolve the work and leave conflict');
select test.err('An overlap cannot be marked corrected', $$select public.resolve_time_leave_conflict(id,'timesheet_corrected','QA correction')
  from public.time_leave_conflicts where user_id='11000000-0000-0000-0000-000000000014' and work_date=public.org_today() limit 1$$,'still overlaps');
select test.noerr('An explicit accepted exception can be recorded', $$select public.resolve_time_leave_conflict(id,'accepted','QA exception')
  from public.time_leave_conflicts where user_id='11000000-0000-0000-0000-000000000014' and work_date=public.org_today()$$);
select test.noerr('Audited accepted exceptions allow review', $$select public.decide_timesheet_day(user_id,work_date,'approved','',review_revision)
  from public.daily_timesheets where user_id='11000000-0000-0000-0000-000000000014' and work_date=public.org_today()$$);
reset role;
select test.logout();

select test.login('11000000-0000-0000-0000-000000000014');
set role authenticated;
select test.ok('Cross-year preview shows one day charged to each year',
 (select count(*)=2 and bool_and(requested=1) from public.preview_leave('annual','2090-12-31','2091-01-01','none',null)));
select test.noerr('Employee submits cross-year leave with per-year allowance', $$select test.qa_leave('2090-12-31','2091-01-01','none','Year boundary QA')$$);
select test.noerr('Employee submits separate scheduled day', $$select test.qa_leave('2091-03-03','2091-03-03','none','Schedule digest QA')$$);
reset role;
select test.logout();

select test.login('11000000-0000-0000-0000-000000000011');
set role authenticated;
select test.noerr('Cross-year leave is approved with the reviewed dates', $$select public.decide_leave(id,'approved','',review_revision)
 from public.leave_requests where user_id='11000000-0000-0000-0000-000000000014' and start_date='2090-12-31'$$);
reset role;
select test.logout();

insert into public.holidays(holiday_date,name) values ('2091-01-01','Fiscal boundary QA') on conflict (holiday_date) do nothing;
select test.ok('Cross-year approved snapshot survives a holiday change',
 (select used=1 from public._leave_balance('11000000-0000-0000-0000-000000000014',2090) where type='annual')
 and (select used=1 from public._leave_balance('11000000-0000-0000-0000-000000000014',2091) where type='annual'));
update public.employee_work_schedules set day_end_min=1080
 where user_id='11000000-0000-0000-0000-000000000014';
select test.login('11000000-0000-0000-0000-000000000011');
set role authenticated;
select test.err('Changed schedule requires review even when entitlement days match',
 $$select public.decide_leave(id,'approved','',review_revision) from public.leave_requests
   where user_id='11000000-0000-0000-0000-000000000014' and start_date='2091-03-03'$$, 'working schedule or holidays changed');
reset role;
select test.logout();

alter table auth.users add column raw_app_meta_data jsonb not null default '{}';
insert into auth.users(id,email,raw_app_meta_data) values
 ('11000000-0000-0000-0000-000000000041','admin11@example.test','{}'),
 ('11000000-0000-0000-0000-000000000042','stl_qa@example.test','{"stl_staged":true}'),
 ('11000000-0000-0000-0000-000000000043','hr11@example.test','{}');
update public.profiles set role='admin' where id='11000000-0000-0000-0000-000000000041';
update public.profiles set role='hr' where id='11000000-0000-0000-0000-000000000043';
select test.ok('Auth-staged account starts inactive', (select not active from public.profiles where id='11000000-0000-0000-0000-000000000042'));
select test.login('11000000-0000-0000-0000-000000000041');
set role authenticated;
select test.ok('Exact normalized email comparison', public.admin_account_email_exists(' STL_QA@example.test ')
  and not public.admin_account_email_exists('stl%qa@example.test'));
select test.err('Invalid provisioning leaves profile inactive',
  $$select public.admin_finish_account('11000000-0000-0000-0000-000000000042',
      '{"full_name":"  ","role":"employee","tracks_time":true}')$$,'profile field lengths');
select test.ok('Failed configuration did not activate the account', (select not active from public.profiles where id='11000000-0000-0000-0000-000000000042'));
select test.noerr('Configuration and creation audit commit together',
  $$select public.admin_finish_account('11000000-0000-0000-0000-000000000042',
      '{"full_name":"Staged QA","role":"employee","tracks_time":true}')$$);
select test.ok('Successful configuration activates and records the creation',
  (select active from public.profiles where id='11000000-0000-0000-0000-000000000042')
   and exists (select 1 from public.audit_logs where action='User account created by System Administrator' and detail like '%stl_qa@example.test%'));
reset role;

select test.login('11000000-0000-0000-0000-000000000043');
set role authenticated;
select test.err('Policy RPC requires an explicit unlimited choice', $$select public.save_leave_policies(
  (select jsonb_agg(jsonb_build_object('type',type,'days_per_year',null,'note','QA')) from public.leave_policies)
)$$,'valid allowance');
select test.noerr('Policy RPC accepts explicit unlimited and zero',
  $$select public.save_leave_policies((select jsonb_agg(jsonb_build_object('type',type,'days_per_year',
    case when type='unpaid' then null else 0 end,'note','QA','unlimited',type='unpaid')) from public.leave_policies))$$);
select test.ok('Unlimited and zero are distinct stored allowances', (select days_per_year is null from public.leave_policies where type='unpaid')
  and (select days_per_year=0 from public.leave_policies where type='annual'));
reset role;
select test.logout();

\o
\echo ===== UPDATE 0011 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when not pass then detail end as detail from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then raise exception 'One or more update 0011 tests failed.'; end if;
end $$;
