-- Local only, runs following 114 fixtures. No production credentials.
do $$ begin if to_regclass('test.results') is null or exists(select 1 from pg_roles where rolname in ('supabase_admin','supabase_auth_admin')) then raise exception 'Local database only.'; end if; end $$;
truncate test.results;
select test.logout();
-- Fresh future project, single eligible employee, exact 8h budget.
create or replace function test.day32() returns date language sql stable as $$select test.week31()+147$$;
grant execute on function test.day32() to authenticated;
create or replace function test.p32() returns uuid language sql immutable as $$select '32000000-0000-0000-0000-000000000001'::uuid$$;
grant execute on function test.p32() to authenticated,service_role;
select test.login(test.pm27('d1')); set role authenticated;
insert into public.projects(id,code,name,pm_id,start_date,deadline,planned_hours,prior_hours)
values(test.p32(),'P32NEW','Queue test',auth.uid(),test.day32(),test.day32(),8,0);
select public.assign_project_member(test.p32(),test.pm27('91'));
select test.ok('Initial plan has 8 hours',(select sum(future_minutes)=480 from public.project_allocation_totals(test.p32())));
select test.ok('New plan not pending',not public.project_replan_pending(test.p32()));
reset role; select test.logout();
-- A normal employee leave request and manager approval.
select test.login(test.pm27('91')); set role authenticated;
insert into public.leave_requests(user_id,type,start_date,end_date,half,reason,status)
values(auth.uid(),'annual',test.day32(),test.day32(),'AM','Queue test','pending');
select test.err('Employee cannot query project plan queue',$$select public.project_replan_pending(test.p32())$$,'Not allowed');
reset role; select test.logout();
select test.ok('Pending leave does not dirty a firm plan',not exists(select 1 from public.project_replan_queue where project_id=test.p32()));
select test.login(test.pm27('b1')); set role authenticated;
select public.decide_leave(id,'approved','',revision) from public.leave_requests where user_id=test.pm27('91') and start_date=test.day32();
reset role; select test.logout();
select test.ok('Leave approval queued assigned project',exists(select 1 from public.project_replan_queue where project_id=test.p32()));
-- Replan using the actual service-only function. Drain the queue in local fixture.
do $$ declare i int; begin for i in 1..100 loop exit when not public.process_next_project_replan(); end loop; end $$;
select test.login(test.pm27('d1')); set role authenticated;
select test.ok('Automatic worker removed pending flag',not public.project_replan_pending(test.p32()));
select test.ok('Half-day absence reduces new plan to four hours',(select sum(future_minutes)=240 from public.project_allocation_totals(test.p32())));
select test.ok('Fixed eight-hour budget remains unchanged',(select planned_hours=8 from public.projects where id=test.p32()));
select test.err('Project Manager cannot execute worker',$$select public.process_next_project_replan()$$,'permission denied');
reset role; select test.logout();

-- HR schedule change creates a queue entry but does not modify approved leave snapshots.
create temp table snapshot32 as select * from public.leave_time_records where user_id=test.pm27('91') and work_date=test.day32();
select test.login(test.pm27('a1')); set role authenticated;
select public.set_employee_schedule(test.pm27('91'),test.day32(),array[1,2,3,4,5]::smallint[],540,720,720,900,'6h revised schedule');
select test.ok('Schedule change queued project',public.project_replan_pending(test.p32()));
reset role; select test.logout();
select test.ok('Approved absence records unchanged',not exists(
  (select * from public.leave_time_records where user_id=test.pm27('91') and work_date=test.day32() except select * from snapshot32)
  union all (select * from snapshot32 except select * from public.leave_time_records where user_id=test.pm27('91') and work_date=test.day32())));
select test.login(test.pm27('d1')); set role authenticated;
select public.rebalance_project_plan(test.p32());
select test.ok('Authorised manual refresh also acknowledges queue',not public.project_replan_pending(test.p32()));
select test.ok('Future forecast reserves revised three-hour morning, leaving three hours',(select sum(future_minutes)=180 from public.project_allocation_totals(test.p32())));
reset role; select test.logout();
select test.login(test.pm27('a1')); set role authenticated;
select test.ok('HR capacity uses revised effective morning rather than approved original minutes',
(select leave_minutes=180 and available_minutes=180 and allocated_minutes=180 from public.capacity_plan(test.day32(),test.day32(),'project',test.p32()) where user_id=test.pm27('91')));
reset role; select test.logout();
-- Cancellation restores capacity using normal workflow; subsequent holiday makes it zero.
select test.login(test.pm27('91')); set role authenticated;
select public.request_leave_cancellation(id,'No longer needed') from public.leave_requests where user_id=auth.uid() and start_date=test.day32();
reset role; select test.logout();
select test.login(test.pm27('b1')); set role authenticated;
select public.decide_leave_cancellation(c.id,'approved','Confirmed') from public.leave_cancellation_requests c join public.leave_requests l on l.id=c.leave_request_id where l.user_id=test.pm27('91') and l.start_date=test.day32();
reset role; select test.logout();
select test.login(test.pm27('d1')); set role authenticated;
select test.ok('Approved cancellation requeues plan',public.project_replan_pending(test.p32()));
select public.rebalance_project_plan(test.p32());
select test.ok('Cancellation restores revised six-hour capacity',(select sum(future_minutes)=360 from public.project_allocation_totals(test.p32())));
reset role; select test.logout();
insert into public.holidays(holiday_date,name) values(test.day32(),'Queue test holiday');
select test.login(test.pm27('d1')); set role authenticated;
select test.ok('Holiday requeues plan',public.project_replan_pending(test.p32()));
select public.rebalance_project_plan(test.p32());
select test.ok('Holiday leaves zero planned hours',(select coalesce(sum(future_minutes),0)=0 from public.project_allocation_totals(test.p32())));
reset role; select test.logout();
select test.login(test.pm27('c2')); set role authenticated;
select test.ok('CHRO sees scoped pending flag',not public.project_replan_pending(test.p32()));
reset role; select test.logout();
select test.login(test.pm27('c1')); set role authenticated;
select test.err('CEO cannot query raw project plan queue',$$select public.project_replan_pending(test.p32())$$,'Not allowed');
reset role; select test.logout();
select test.login(test.pm27('c3')); set role authenticated;
select test.err('System Administrator cannot query project planning queue',$$select public.project_replan_pending(test.p32())$$,'Not allowed');
reset role; select test.logout();
select test.login(test.pm27('c4')); set role authenticated;
select test.err('Team Leader cannot query project planning queue',$$select public.project_replan_pending(test.p32())$$,'Not allowed');
reset role; select test.logout();
select test.login(test.pm27('b1')); set role authenticated;
select test.err('Manager cannot query project planning queue',$$select public.project_replan_pending(test.p32())$$,'Not allowed');
reset role; select test.logout();
select test.login(test.pm27('d2')); set role authenticated;
select test.err('Other Project Manager cannot query project planning queue',$$select public.project_replan_pending(test.p32())$$,'Not allowed');
reset role; select test.logout();

-- Actual effort changes the remaining fixed budget only after approval.
create or replace function test.employee32() returns uuid language sql immutable as $$select '32000000-0000-0000-0000-000000000002'::uuid$$;
create or replace function test.actualproject32() returns uuid language sql immutable as $$select '32000000-0000-0000-0000-000000000003'::uuid$$;
grant execute on function test.employee32(),test.actualproject32() to authenticated;
insert into auth.users(id,email,raw_user_meta_data) values(test.employee32(),'actual32@pm.test','{"full_name":"Actual32 Employee"}');
select public.operator_set_role(test.employee32(),'employee',test.pm27('b1'),'local fixture');
update public.profiles set active=true,tracks_time=true where id=test.employee32();
select test.login(test.pm27('a1')); set role authenticated;
select public.set_employee_schedule(test.employee32(),public.org_today(),array[1,2,3,4,5,6,7]::smallint[],540,780,780,1020,'8-hour test day');
reset role; select test.logout();
select test.login(test.pm27('d1')); set role authenticated;
insert into public.projects(id,code,name,pm_id,start_date,deadline,planned_hours,prior_hours)
values(test.actualproject32(),'P32ACT','Actual-work queue test',auth.uid(),public.org_today(),public.org_today(),8,0);
select public.assign_project_member(test.actualproject32(),test.employee32());
select test.ok('Initial approved-actual fixture plans the full eight hours',(select sum(future_minutes)=480 from public.project_allocation_totals(test.actualproject32())));
reset role; select test.logout();
select test.login(test.employee32()); set role authenticated;
insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
values(auth.uid(),public.org_today(),test.actualproject32(),'Work','Two hours work','09:00','11:00',0);
select public.submit_timesheet_day(public.org_today());
reset role; select test.logout();
select test.ok('Submitting actual time does not consume budget before approval',not exists(select 1 from public.project_replan_queue where project_id=test.actualproject32()));
select test.login(test.pm27('b1')); set role authenticated;
select public.decide_timesheet_day(test.employee32(),public.org_today(),'approved','',(select revision from public.daily_timesheets where user_id=test.employee32() and work_date=public.org_today()));
reset role; select test.logout();
select test.login(test.pm27('d1')); set role authenticated;
select test.ok('Approved actual time queues project',public.project_replan_pending(test.actualproject32()));
select public.rebalance_project_plan(test.actualproject32());
select test.ok('Two approved actual hours leave six hours of future plan',(select sum(future_minutes)=360 from public.project_allocation_totals(test.actualproject32())));
select test.ok('Actual budget remains eight hours',(select planned_hours=8 from public.projects where id=test.actualproject32()));
reset role; select test.logout();

select test.ok('Anonymous cannot execute worker',not has_function_privilege('anon','public.process_next_project_replan()','execute'));
select test.ok('Authenticated cannot execute worker',not has_function_privilege('authenticated','public.process_next_project_replan()','execute'));
select test.ok('Service role is allowed worker',has_function_privilege('service_role','public.process_next_project_replan()','execute'));
select test.ok('Queue itself cannot be selected by ordinary user',not has_table_privilege('authenticated','public.project_replan_queue','select'));
select test.ok('Private queue helper cannot be called directly',not has_function_privilege('authenticated','public._queue_project_replan(uuid)','execute'));
select * from test.results order by n;
do $$ begin if exists(select 1 from test.results where not pass) then raise exception 'UPDATE 0032 assertion failed'; end if; end $$;
