-- LOCAL ONLY. Run after migration 0027 fixture (109) and migration 0028.
do $$ begin
  if to_regclass('test.results') is null or exists(select 1 from pg_roles where rolname in ('supabase_admin','supabase_auth_admin')) then raise exception 'Local database only.'; end if;
end $$;
truncate test.results;
select test.logout();
insert into auth.users(id,email,raw_user_meta_data) values
(test.pm27('c1'),'ceo28@pm.test','{"full_name":"QA CEO"}'),
(test.pm27('c2'),'chro28@pm.test','{"full_name":"QA CHRO"}'),
(test.pm27('c3'),'admin28@pm.test','{"full_name":"QA Administrator"}'),
(test.pm27('c4'),'leader28@pm.test','{"full_name":"QA Leader"}'),
(test.pm27('c5'),'manager28@pm.test','{"full_name":"QA Other Manager"}'),
(test.pm27('c6'),'employee28@pm.test','{"full_name":"QA Other Employee"}');
select public.operator_set_role(test.pm27('c1'),'ceo',null,'local fixture');
select public.operator_set_role(test.pm27('c2'),'chro',test.pm27('c1'),'local fixture');
select public.operator_set_role(test.pm27('c3'),'admin',null,'local fixture');
select public.operator_set_role(test.pm27('c4'),'leader',test.pm27('b1'),'local fixture');
select public.operator_set_role(test.pm27('c5'),'manager',test.pm27('c2'),'local fixture');
select public.operator_set_role(test.pm27('c6'),'employee',test.pm27('c5'),'local fixture');
select public.operator_set_role(test.pm27('b1'),'manager',test.pm27('c2'),'local fixture');
select public.operator_set_role(test.pm27('a1'),'hr',test.pm27('c2'),'local fixture');
update public.profiles set active=true where id in (test.pm27('c1'),test.pm27('c2'),test.pm27('c3'),test.pm27('c4'),test.pm27('c5'),test.pm27('c6'));
update public.profiles set tracks_time=true where id in (test.pm27('c2'),test.pm27('c4'),test.pm27('c6'));
-- A pending day belonging to the other manager is used for real denial assertions.
select test.login(test.pm27('a1')); set role authenticated;
select public.assign_project_member(test.pm27('fb'),test.pm27('c6'));
reset role; select test.logout();
select test.login(test.pm27('c6')); set role authenticated;
insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
values(auth.uid(),public.org_today(),test.pm27('fb'),'QA work','Synthetic other team work','10:00','11:00',0);
select public.submit_timesheet_day(public.org_today());
reset role; select test.logout();
-- HR retains approved scope and can assign CHRO, set date-specific plans.
select test.login(test.pm27('a1')); set role authenticated;
select test.ok('HR sees organisation profiles',exists(select 1 from public.profiles where id=test.pm27('c6')));
select test.ok('HR sees approved employee entries',exists(select 1 from public.time_entries where user_id=test.pm27('e1')));
select test.ok('HR project scope is retained',exists(select 1 from public.capacity_plan(test.week27(),test.week27()+6,'project',test.pm27('fa'),'week')));
select test.ok('HR organisation capacity is retained',exists(select 1 from public.capacity_forecast(test.week27(),test.week27()+6,'org',null)));
select test.ok('HR named report retained',exists(select 1 from public.project_effort_detail(public.org_today(),public.org_today(),test.pm27('fa')) where employee_id=test.pm27('e1') and approved_minutes=90));
select test.ok('HR can see candidate departments',exists(select 1 from public.project_candidate_departments(test.pm27('fa'))));
select test.ok('HR can assign CHRO',public.assign_project_member(test.pm27('fa'),test.pm27('c2')) is not null);
select test.ok('HR may plan an employee on a project',public.set_project_allocation(test.pm27('fa'),test.pm27('c2'),test.week27(),test.week27()+6,8) is not null);
select test.err('HR cannot decide another employee time',$$select public.decide_timesheet_day(test.pm27('c6'),public.org_today(),'approved',null,1)$$,'assigned|allowed|approver|permission');
select test.err('HR cannot use CEO exclusive export',$$select * from public.executive_project_effort(public.org_today(),public.org_today(),null)$$,'Not allowed');
reset role; select test.logout();
-- Manager only sees assigned people; PM still owns named report but no capacity.
select test.login(test.pm27('b1')); set role authenticated;
select test.ok('Manager can see direct employee',exists(select 1 from public.profiles where id=test.pm27('e1')));
select test.ok('Manager cannot see other manager employee',not exists(select 1 from public.profiles where id=test.pm27('c6')));
select test.ok('Manager gets own team capacity but not foreign worker',exists(select 1 from public.capacity_plan(test.week27(),test.week27()+6,'team',null,'week') where user_id=test.pm27('e1')) and not exists(select 1 from public.capacity_plan(test.week27(),test.week27()+6,'team',null,'week') where user_id=test.pm27('c6')));
select test.err('Manager cannot request organisation capacity',$$select * from public.capacity_forecast(test.week27(),test.week27()+6,'org',null)$$,'Not allowed');
select test.err('Manager cannot request project capacity',$$select * from public.capacity_allocation_breakdown(test.week27(),test.week27()+6,'project',test.pm27('fa'))$$,'Not allowed');
select test.err('Manager cannot run payroll',$$select * from public.payroll_summary_export(public.org_today(),public.org_today(),null)$$,'Only HR|Not allowed');
reset role; select test.logout();
select test.login(test.pm27('d1')); set role authenticated;
select test.ok('PM own project named report and former/assigned identities',exists(select 1 from public.project_effort_detail(public.org_today(),public.org_today(),test.pm27('fa')) where employee_id=test.pm27('e1') and approved_minutes=90));
select test.ok('PM sees project member profile',exists(select 1 from public.profiles where id=test.pm27('e1')));
select test.ok('PM cannot read unrelated raw profile',not exists(select 1 from public.profiles where id=test.pm27('c6')));
select test.ok('PM can search eligible candidate without opening raw profile',exists(select 1 from public.project_assignment_candidates(test.pm27('fa'),'employee28','','') where id=test.pm27('c6')));
select test.err('PM cannot forecast capacity even for own project',$$select * from public.capacity_forecast(test.week27(),test.week27()+6,'project',test.pm27('fa'))$$,'Not allowed');
select test.err('PM cannot call capacity plan directly',$$select * from public.capacity_plan(test.week27(),test.week27()+6,'project',test.pm27('fa'),'week')$$,'Not allowed');
select test.err('PM cannot call allocation breakdown',$$select * from public.capacity_allocation_breakdown(test.week27(),test.week27()+6,'project',test.pm27('fa'))$$,'Not allowed');
select test.err('PM cannot see other project detailed report',$$select * from public.project_effort_detail(public.org_today(),public.org_today(),test.pm27('fb'))$$,'Not allowed');
select test.ok('PM still sees plans assigned to own project',exists(select 1 from public.project_allocations where project_id=test.pm27('fa') and employee_id=test.pm27('c2')));
reset role; select test.logout();
-- CHRO retains HR oversight plus own decision queue.
select test.login(test.pm27('c2')); set role authenticated;
select test.ok('CHRO can read organisation capacity',exists(select 1 from public.capacity_plan(test.week27(),test.week27()+6,'org',null,'week')));
select test.ok('CHRO can read own assigned HR/manager team',exists(select 1 from public.capacity_plan(test.week27(),test.week27()+6,'team',null,'week') where user_id=test.pm27('a1')));
select test.ok('CHRO sees own project plan',exists(select 1 from public.my_project_plan(test.week27(),test.week27()+6) where project_id=test.pm27('fa') and planned_minutes=480));
insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
values(auth.uid(),public.org_today(),test.pm27('fa'),'QA review','Synthetic CHRO work','09:00','10:00',0);
select public.submit_timesheet_day(public.org_today());
reset role; select test.logout();
-- Executive aggregated input/output; raw records and detailed exports denied.
select test.login(test.pm27('c1')); set role authenticated;
select test.ok('CEO sees directly assigned CHRO profile',exists(select 1 from public.profiles where id=test.pm27('c2')));
select test.ok('CEO cannot browse employee or manager profiles',not exists(select 1 from public.profiles where id in (test.pm27('e1'),test.pm27('b1'))));
select test.ok('CEO cannot read raw unrelated time entries',not exists(select 1 from public.time_entries where user_id=test.pm27('e1')));
select test.ok('CEO cannot read unrelated timesheet day',not exists(select 1 from public.daily_timesheets where user_id=test.pm27('e1')));
select test.ok('CEO cannot read member roster',not exists(select 1 from public.project_members where project_id=test.pm27('fa')));
select test.ok('CEO cannot read employee allocations',not exists(select 1 from public.project_allocations where project_id=test.pm27('fa')));
select test.ok('CEO can get project catalogue without raw other project',exists(select 1 from public.executive_project_catalog() where id=test.pm27('fb')) and not exists(select 1 from public.projects where id=test.pm27('fb')));
select test.ok('CEO aggregate approved pending and draft match known totals', (select approved_minutes=90 and pending_minutes=60 and draft_minutes=60 from public.executive_project_effort(public.org_today(),public.org_today(),test.pm27('fa'))));
select test.ok('CEO aggregate same period plan equals 8h', (select planned_minutes=480 from public.executive_project_effort(test.week27(),test.week27()+6,test.pm27('fa'))));
select test.ok('CEO aggregate return contains no identity fields',not exists(select 1 from public.executive_project_effort(public.org_today(),public.org_today(),null) r where to_jsonb(r) ?| array['employee_id','employee_name','pm_name','pm_id','task']));
select test.err('CEO cannot access detailed project effort',$$select * from public.project_effort_detail(public.org_today(),public.org_today(),null)$$,'Not allowed');
select test.err('CEO cannot access legacy detailed CSV',$$select * from public.project_effort_export(public.org_today(),public.org_today())$$,'Not allowed');
select test.err('CEO cannot read person days of unrelated worker',$$select * from public.person_days(test.pm27('e1'),public.org_today(),public.org_today())$$,'Not allowed');
select test.err('CEO cannot read unrelated worker leave balance',$$select * from public.leave_balance(test.pm27('e1'),extract(year from public.org_today())::int)$$,'Not allowed');
select test.err('CEO cannot get capacity forecast',$$select * from public.capacity_forecast(test.week27(),test.week27()+6,'team',null)$$,'Not allowed');
select test.err('CEO cannot get org capacity plan',$$select * from public.capacity_plan(test.week27(),test.week27()+6,'org',null,'week')$$,'Not allowed');
select test.err('CEO cannot get project allocation breakdown',$$select * from public.capacity_allocation_breakdown(test.week27(),test.week27()+6,'project',test.pm27('fa'))$$,'Not allowed');
select test.err('CEO cannot use individual team availability',$$select * from public.team_availability(public.org_today())$$,'Not allowed');
select test.ok('CEO can fetch CHRO pending daily timesheet',exists(select 1 from public.daily_timesheets where user_id=test.pm27('c2') and status='submitted'));
select test.noerr('CEO can approve directly assigned CHRO',$$select public.decide_timesheet_day(test.pm27('c2'),public.org_today(),'approved',null,(select revision from public.daily_timesheets where user_id=test.pm27('c2') and work_date=public.org_today()))$$);
select test.ok('Aggregate moves 60 min from pending into approved',(select approved_minutes=150 and pending_minutes=0 from public.executive_project_effort(public.org_today(),public.org_today(),test.pm27('fa'))));
select test.noerr('CEO utilisaton aggregate stays available',$$select public.utilisation_overview(public.org_today(),public.org_today(),'week')$$);
reset role; select test.logout();
-- Employees, Team Leaders and Administrator don't obtain business-wide capabilities.
select test.login(test.pm27('e1')); set role authenticated;
select test.ok('Employee sees own timesheet',exists(select 1 from public.time_entries where user_id=auth.uid()));
select test.ok('Employee cannot read other profile',not exists(select 1 from public.profiles where id=test.pm27('e2')));
select test.err('Employee cannot get executive report',$$select * from public.executive_project_effort(public.org_today(),public.org_today(),null)$$,'Not allowed');
reset role; select test.logout();
select test.login(test.pm27('c4')); set role authenticated;
select test.ok('Team Leader has no raw team access',not exists(select 1 from public.profiles where id=test.pm27('e1')));
select test.err('Team Leader cannot access capacity',$$select * from public.capacity_plan(test.week27(),test.week27()+6,'team',null,'week')$$,'Not allowed');
select test.err('Team Leader cannot decide employee time',$$select public.decide_timesheet_day(test.pm27('c6'),public.org_today(),'approved',null,1)$$,'assigned|allowed|approver|permission');
reset role; select test.logout();
select test.login(test.pm27('c3')); set role authenticated;
select test.ok('Admin account administration still works',exists(select 1 from public.profiles where id=test.pm27('c6')));
select test.ok('Admin cannot read business project records',not exists(select 1 from public.projects where id=test.pm27('fa')));
select test.ok('Admin cannot see raw worked time',not exists(select 1 from public.time_entries where user_id=test.pm27('e1')));
select test.err('Admin cannot access business capacity',$$select * from public.capacity_plan(test.week27(),test.week27()+6,'org',null,'week')$$,'Not allowed');
select test.err('Admin cannot get executive report',$$select * from public.executive_project_effort(public.org_today(),public.org_today(),null)$$,'Not allowed');
reset role; select test.logout();
-- Existing project ownership must not survive a role downgrade as a data permission.
select public.operator_set_role(test.pm27('d2'),'employee',test.pm27('b1'),'local fixture: former PM');
select test.login(test.pm27('d2')); set role authenticated;
select test.ok('Former PM cannot read other employee roster',not exists(select 1 from public.project_members where project_id=test.pm27('fb') and employee_id=test.pm27('c6')));
select test.ok('Former PM cannot read other employee worked time',not exists(select 1 from public.time_entries where project_id=test.pm27('fb') and user_id=test.pm27('c6')));
select test.ok('Former PM cannot run project hours aggregate',not exists(select 1 from public.project_hours()));
select test.err('Former PM cannot run project effort',$$select * from public.project_effort_detail(public.org_today(),public.org_today(),test.pm27('fb'))$$,'Not allowed');
reset role; select test.logout();
select test.ok('New functions not callable anonymously' ,not has_function_privilege('anon','public.executive_project_effort(date,date,uuid)','execute') and not has_function_privilege('anon','public.executive_project_catalog()','execute') and not has_function_privilege('anon','public.project_candidate_departments(uuid)','execute'));
select * from test.results where not pass;
do $$ begin if exists(select 1 from test.results where not pass) then raise exception 'UPDATE 0028 test assertion failed'; end if; end $$;
