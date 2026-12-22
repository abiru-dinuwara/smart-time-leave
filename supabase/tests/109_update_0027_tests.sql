-- LOCAL ONLY — project management, allocation lifecycle, access and reporting.
do $$ begin
  if to_regclass('test.results') is null or exists(select 1 from pg_roles where rolname in ('supabase_admin','supabase_auth_admin')) then
    raise exception 'Local database only.';
  end if;
end $$;
truncate test.results;
select test.logout();
create or replace function test.pm27(p text) returns uuid language sql immutable as $$
select ('27000000-0000-0000-0000-0000000000'||p)::uuid $$;
create or replace function test.week27() returns date language sql stable as $$
select public.org_today()+((8-extract(isodow from public.org_today())::int)%7)+14 $$;
grant execute on function test.pm27(text),test.week27() to authenticated;
update public.org_settings set allowed_email_domain=null, work_days='{1,2,3,4,5,6,7}' where id;
delete from public.holidays where holiday_date between public.org_today()-2 and test.week27()+30;
insert into auth.users(id,email,raw_user_meta_data) values
(test.pm27('a1'),'hr27@pm.test','{"full_name":"PM27 HR"}'),
(test.pm27('b1'),'manager27@pm.test','{"full_name":"PM27 Manager"}'),
(test.pm27('d1'),'pm27@pm.test','{"full_name":"PM27 Owner"}'),
(test.pm27('d2'),'pm27b@pm.test','{"full_name":"PM27 Other Owner"}'),
(test.pm27('e1'),'e127@pm.test','{"full_name":"PM27 Alice"}'),
(test.pm27('e2'),'e227@pm.test','{"full_name":"PM27 Bob"}'),
(test.pm27('e3'),'e327@pm.test','{"full_name":"PM27 Non tracker"}'),
(test.pm27('e4'),'e427@pm.test','{"full_name":"PM27 Inactive"}'),
(test.pm27('e5'),'e527@pm.test','{"full_name":"PM27 Unassigned"}');
select public.operator_set_role(test.pm27('a1'),'hr',null,'local fixture');
select public.operator_set_role(test.pm27('b1'),'manager',null,'local fixture');
select public.operator_set_role(test.pm27('d1'),'pm',test.pm27('b1'),'local fixture');
select public.operator_set_role(test.pm27('d2'),'pm',test.pm27('b1'),'local fixture');
select public.operator_set_role(test.pm27('e1'),'employee',test.pm27('b1'),'local fixture');
select public.operator_set_role(test.pm27('e2'),'employee',test.pm27('b1'),'local fixture');
select public.operator_set_role(test.pm27('e3'),'employee',test.pm27('b1'),'local fixture');
select public.operator_set_role(test.pm27('e4'),'employee',test.pm27('b1'),'local fixture');
select public.operator_set_role(test.pm27('e5'),'employee',test.pm27('b1'),'local fixture');
update public.profiles set active=true, tracks_time=true, department='PM27 Delivery' where id::text like '27000000-%';
update public.profiles set tracks_time=false where id=test.pm27('e3');
update public.profiles set active=false where id=test.pm27('e4');
select test.login(test.pm27('a1')); set role authenticated;
select public.set_employee_schedule(test.pm27('e1'),public.org_today(),array[1,2,3,4,5]::smallint[],540,780,780,1020,'PM27 40h');
select public.set_employee_schedule(test.pm27('e2'),public.org_today(),array[1,3,5]::smallint[],540,720,720,900,'PM27 18h');
reset role; select test.logout();

-- Own project creation and ownership, edits, dates, and assignment.
select test.login(test.pm27('d1')); set role authenticated;
select test.noerr('PM creates owned project with lifetime budget and prior hours',
$$insert into public.projects(id,code,name,pm_id,start_date,deadline,planned_hours,prior_hours)
values(test.pm27('fa'),'PM27A','QA project',auth.uid(),public.org_today()-10,test.week27()+30,100,10)$$);
select test.err('PM cannot create a project for another PM',
$$insert into public.projects(code,name,pm_id) values('PM27BAD','Bad owner',test.pm27('d2'))$$,'row-level security');
select test.err('PM refuses reversed project dates',
$$update public.projects set deadline=start_date-1 where id=test.pm27('fa')$$,'deadline cannot be before');
select test.noerr('PM edits own name and budget',
$$update public.projects set name='QA project updated',planned_hours=120 where id=test.pm27('fa')$$);
select test.ok('Candidate list returns eligible employees only',
(select count(*)=3 and bool_and(id in(test.pm27('d2'),test.pm27('e1'),test.pm27('e2'),test.pm27('e5'),test.pm27('b1'),test.pm27('a1'))) from public.project_assignment_candidates(test.pm27('fa'),'PM27','PM27 Delivery','employee')));
select test.ok('Search finds exact employee by email',
(select count(*)=1 and bool_and(id=test.pm27('e1')) from public.project_assignment_candidates(test.pm27('fa'),'e127@pm.test','','')));
select test.ok('Assign Alice',public.assign_project_member(test.pm27('fa'),test.pm27('e1')) is not null);
select test.ok('Assign Bob',public.assign_project_member(test.pm27('fa'),test.pm27('e2')) is not null);
select test.err('Duplicate assignment is blocked',$$select public.assign_project_member(test.pm27('fa'),test.pm27('e1'))$$,'already assigned');
select test.err('Inactive employee cannot be assigned',$$select public.assign_project_member(test.pm27('fa'),test.pm27('e4'))$$,'inactive');
select test.err('Non tracker cannot be assigned',$$select public.assign_project_member(test.pm27('fa'),test.pm27('e3'))$$,'track time');
select test.ok('Project listing counts the same two eligible assignees',(select eligible_assigned=2 from public.project_team_counts() where project_id=test.pm27('fa')));
select test.ok('Assigned employee is removed from candidate picker',not exists(select 1 from public.project_assignment_candidates(test.pm27('fa'),'Alice','','')));
select test.ok('Plan Alice 20h',public.set_project_allocation(test.pm27('fa'),test.pm27('e1'),test.week27(),test.week27()+6,20,'Build') is not null);
select test.ok('Plan Bob 9h',public.set_project_allocation(test.pm27('fa'),test.pm27('e2'),test.week27(),test.week27()+6,9,'Test') is not null);
select test.ok('Owner can plan own work without self assignment',public.set_project_allocation(test.pm27('fa'),auth.uid(),test.week27(),test.week27()+6,7,'Manage') is not null);
select test.err('Unassigned employee cannot receive an allocation',$$select public.set_project_allocation(test.pm27('fa'),test.pm27('e5'),test.week27(),test.week27()+6,5)$$,'ALLOCATION_NOT_MEMBER');
select test.err('Overlap is blocked',$$select public.set_project_allocation(test.pm27('fa'),test.pm27('e1'),test.week27()+1,test.week27()+7,5)$$,'ALLOCATION_OVERLAP');
select test.err('Invalid fractional hours are blocked',$$select public.set_project_allocation(test.pm27('fa'),test.pm27('e1'),test.week27()+7,test.week27()+13,0.1)$$,'between 0.5 and 80');
select test.err('Outside project window is blocked',$$select public.set_project_allocation(test.pm27('fa'),test.pm27('e1'),test.week27()+31,test.week27()+35,5)$$,'within the project');
select test.err('Project deadline cannot strand live plan',$$update public.projects set deadline=test.week27() where id=test.pm27('fa')$$,'Adjust the affected');
select test.ok('Edit existing plan without duplicate',
(select public.set_project_allocation(test.pm27('fa'),test.pm27('e1'),test.week27(),test.week27()+6,25,'Build updated',id) is not null from public.project_allocations where project_id=test.pm27('fa') and employee_id=test.pm27('e1')));
select test.ok('PM report includes assigned people with no actuals',
(select count(*)=3 and sum(planned_minutes)=41*60 and sum(approved_minutes)=0 and sum(pending_minutes)=0 and sum(draft_minutes)=0
 from public.project_effort_detail(test.week27(),test.week27()+6,test.pm27('fa'))));
select test.ok('Alice planned 25h and available 40h',
(select allocated_minutes=1500 and available_minutes=2400 from public.capacity_plan(test.week27(),test.week27()+6,'project',test.pm27('fa'),'week') where user_id=test.pm27('e1')));
select test.ok('Bob part-time planned 9h and available 18h',
(select allocated_minutes=540 and available_minutes=1080 from public.capacity_plan(test.week27(),test.week27()+6,'project',test.pm27('fa'),'week') where user_id=test.pm27('e2')));
select test.noerr('Add milestone', $$insert into public.project_milestones(project_id,name,kind,milestone_date) values(test.pm27('fa'),'Release','release',test.week27())$$);
select test.noerr('Update milestone', $$update public.project_milestones set milestone_date=test.week27()+1 where project_id=test.pm27('fa')$$);
select test.ok('Milestone saves actual dated event',exists(select 1 from public.project_milestones where project_id=test.pm27('fa') and milestone_date=test.week27()+1));
select test.noerr('Remove milestone',$$delete from public.project_milestones where project_id=test.pm27('fa')$$);
reset role; select test.logout();

-- Other PM's concurrent plan is counted in capacity but not exposed as a project name.
select test.login(test.pm27('d2')); set role authenticated;
insert into public.projects(id,code,name,pm_id) values(test.pm27('fb'),'PM27B','Other project',auth.uid());
select public.assign_project_member(test.pm27('fb'),test.pm27('e1'));
select public.set_project_allocation(test.pm27('fb'),test.pm27('e1'),test.week27(),test.week27()+6,20);
select test.err('Other PM cannot fetch owner report',$$select * from public.project_effort_detail(test.week27(),test.week27()+6,test.pm27('fa'))$$,'Not allowed');
select test.err('Other PM cannot change owner allocation',$$select public.set_project_allocation(test.pm27('fa'),test.pm27('e1'),test.week27(),test.week27()+6,5)$$,'projects you manage');
select test.err('Other PM cannot browse owner candidates',$$select * from public.project_assignment_candidates(test.pm27('fa'))$$,'Not allowed');
select test.err('Other PM cannot read owner capacity',$$select * from public.capacity_plan(test.week27(),test.week27()+6,'project',test.pm27('fa'))$$,'Not allowed');
reset role; select test.logout();

select test.login(test.pm27('d1')); set role authenticated;
select test.ok('Combined plans detect 45h on 40h schedule',
(select allocated_minutes=2700 and available_minutes=2400 from public.capacity_plan(test.week27(),test.week27()+6,'project',test.pm27('fa'),'week') where user_id=test.pm27('e1')));
select test.ok('Other project commitments are counted but not named',
(select count(*)=2 and sum(allocated_minutes)=2700 and bool_or(project_id is null and code='OTHER' and allocated_minutes=1200) and not bool_or(code='PM27B') from public.capacity_allocation_breakdown(test.week27(),test.week27()+6,'project',test.pm27('fa')) where user_id=test.pm27('e1')));
select test.ok('Team counts cannot expose another PM project',not exists(select 1 from public.project_team_counts() where project_id=test.pm27('fb')));
select test.ok('Owner report still only contains own 25h for Alice',
(select planned_minutes=1500 from public.project_effort_detail(test.week27(),test.week27()+6,test.pm27('fa')) where employee_id=test.pm27('e1')));
select test.ok('All-project report never returns another PM project',not exists(select 1 from public.project_effort_detail(test.week27(),test.week27()+6) where project_id=test.pm27('fb')));
reset role; select test.logout();

select test.login(test.pm27('e1')); set role authenticated;
select test.ok('Employee sees own assigned project hours', (select count(*)=2 and sum(planned_minutes)=2700 from public.my_project_plan(test.week27(),test.week27()+6)));
select test.ok('Employee cannot read other employee allocations',not exists(select 1 from public.project_allocations where employee_id=test.pm27('e2')));
select test.err('Employee cannot access project manager report',$$select * from public.project_effort_detail(test.week27(),test.week27()+6,test.pm27('fa'))$$,'Not allowed');
select test.ok('Employee timesheet project permission follows assignment',exists(select 1 from public.my_loggable_projects() where id=test.pm27('fa')));
insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
values(auth.uid(),public.org_today(),test.pm27('fa'),'Test','Synthetic project work','09:00','11:00',30);
select public.submit_timesheet_day(public.org_today());
reset role; select test.logout();
select test.login(test.pm27('e2')); set role authenticated;
insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
values(auth.uid(),public.org_today(),test.pm27('fa'),'Test','Synthetic draft','10:00','11:00',0);
reset role; select test.logout();
select test.login(test.pm27('d1')); set role authenticated;
select test.ok('Unsubmitted time is separate and not actual',
(select approved_minutes=0 and pending_minutes=0 and draft_minutes=60 from public.project_effort_detail(public.org_today(),public.org_today(),test.pm27('fa')) where employee_id=test.pm27('e2')));
select test.ok('Pending time is distinct from approved',
(select approved_minutes=0 and pending_minutes=90 and draft_minutes=0 from public.project_effort_detail(public.org_today(),public.org_today(),test.pm27('fa')) where employee_id=test.pm27('e1')));
select test.err('PM cannot approve employee timesheet',$$select public.decide_timesheet_day(test.pm27('e1'),public.org_today(),'approved',null,1)$$,'assigned Manager|allowed|approver|permission');
reset role; select test.logout();
select test.login(test.pm27('b1')); set role authenticated;
select public.decide_timesheet_day(test.pm27('e1'),public.org_today(),'approved',null,(select revision from public.daily_timesheets where user_id=test.pm27('e1') and work_date=public.org_today()));
reset role; select test.logout();

select test.login(test.pm27('d1')); set role authenticated;
select test.ok('Approved effort is 1.5h after break',
(select approved_minutes=90 and pending_minutes=0 from public.project_effort_detail(public.org_today(),public.org_today(),test.pm27('fa')) where employee_id=test.pm27('e1')));
select test.ok('Lifetime confirmed app hours exclude prior and pending',
(select approved_hours=1.5 and pending_hours=0 from public.project_hours() where project_id=test.pm27('fa')));
select public.unassign_project_member(test.pm27('fa'),test.pm27('e1'));
select test.ok('Unassign retains plan row but ends future work',
exists(select 1 from public.project_allocations where project_id=test.pm27('fa') and employee_id=test.pm27('e1') and ended_on=public.org_today()));
select test.ok('Unassign preserves approved historical effort and shows former member',
(select team_status='Former / historical' and approved_minutes=90 from public.project_effort_detail(public.org_today(),public.org_today(),test.pm27('fa')) where employee_id=test.pm27('e1')));
select test.ok('Unassign keeps assignment history',
exists(select 1 from public.project_members where project_id=test.pm27('fa') and employee_id=test.pm27('e1') and not active and unassigned_at is not null));
select public.assign_project_member(test.pm27('fa'),test.pm27('e1'));
select test.ok('Reassign does not revive ended plan',
(select planned_minutes=0 from public.project_effort_detail(test.week27(),test.week27()+6,test.pm27('fa')) where employee_id=test.pm27('e1')));
select test.ok('Reassign can create replacement plan in same dates',public.set_project_allocation(test.pm27('fa'),test.pm27('e1'),test.week27(),test.week27()+6,10) is not null);
update public.projects set status='archived' where id=test.pm27('fa');
select test.err('Archived project refuses new plan',$$select public.set_project_allocation(test.pm27('fa'),test.pm27('e1'),test.week27()+7,test.week27()+13,5)$$,'Reactivate');
select test.err('Archived project refuses assignment',$$select public.assign_project_member(test.pm27('fa'),test.pm27('e5'))$$,'archived');
select test.ok('Archive ends future plans for everyone',
(select sum(planned_minutes)=0 from public.project_effort_detail(test.week27(),test.week27()+6,test.pm27('fa'))));
update public.projects set status='active' where id=test.pm27('fa');
select test.ok('Reactivation does not restore stale plans',
(select sum(planned_minutes)=0 from public.project_effort_detail(test.week27(),test.week27()+6,test.pm27('fa'))));
select test.ok('Owner can plan again after reactivation',public.set_project_allocation(test.pm27('fa'),auth.uid(),test.week27(),test.week27()+6,7) is not null);
select test.ok('End planned work preserves assignment and history',
(select public.remove_project_allocation(id) from public.project_allocations where project_id=test.pm27('fa') and employee_id=auth.uid() and ended_on is null));
select test.ok('Ended plan does not count in period',
(select planned_minutes=0 from public.project_effort_detail(test.week27(),test.week27()+6,test.pm27('fa')) where employee_id=auth.uid()));
select test.ok('New plan after reactivation',public.set_project_allocation(test.pm27('fa'),test.pm27('e2'),test.week27(),test.week27()+6,6) is not null);
reset role; select test.logout();
update public.profiles set tracks_time=false where id=test.pm27('e2');
select test.login(test.pm27('d1')); set role authenticated;
select test.ok('Disabling tracking ends plan and excludes from project capacity',not exists(select 1 from public.capacity_plan(test.week27(),test.week27()+6,'project',test.pm27('fa')) where user_id=test.pm27('e2')));
select test.ok('Eligible team count excludes non tracker but retains unavailable count',(select eligible_assigned=1 and unavailable_assigned=1 from public.project_team_counts() where project_id=test.pm27('fa')));
select test.ok('Unavailable team member is labelled, not silently hidden in report',
(select team_status='Unavailable' and planned_minutes=0 from public.project_effort_detail(test.week27(),test.week27()+6,test.pm27('fa')) where employee_id=test.pm27('e2')));
reset role; select test.logout();
select test.ok('New RPCs not executable by anonymous',not has_function_privilege('anon','public.project_effort_detail(date,date,uuid)','execute') and not has_function_privilege('anon','public.project_assignment_candidates(uuid,text,text,text)','execute') and not has_function_privilege('anon','public.my_project_plan(date,date)','execute'));
select * from test.results where not pass;
do $$ begin if exists(select 1 from test.results where not pass) then raise exception 'UPDATE 0027 test assertion failed'; end if; end $$;
