-- Local only, following 109 through 113 fixtures.
do $$ begin if to_regclass('test.results') is null or exists(select 1 from pg_roles where rolname in ('supabase_admin','supabase_auth_admin')) then raise exception 'Local database only.'; end if; end $$;
truncate test.results;
select test.logout();
insert into auth.users(id,email,raw_user_meta_data)
select test.pm27(x),'plan31-'||x||'@pm.test',jsonb_build_object('full_name','Plan31 '||x) from unnest(array['91','92','93','94','95','96']) x;
select public.operator_set_role(test.pm27(x),'employee',test.pm27('b1'),'local fixture') from unnest(array['91','92','93','94','95','96']) x;
update public.profiles set active=true,tracks_time=true where id in (select test.pm27(x) from unnest(array['91','92','93','94','95','96']) x);
select test.login(test.pm27('a1')); set role authenticated;
select public.set_employee_schedule(test.pm27(x),public.org_today(),array[1,2,3,4,5]::smallint[],540,780,780,1020,'40h QA') from unnest(array['91','92','93','94','95']) x;
select public.set_employee_schedule(test.pm27('96'),public.org_today(),array[1,3,5]::smallint[],540,720,720,900,'18h QA');
reset role; select test.logout();
-- Use a clean future Monday, beyond prior fixtures.
create or replace function test.week31() returns date language sql stable as $$select test.week27()+42$$;
grant execute on function test.week31() to authenticated;
select test.login(test.pm27('d1')); set role authenticated;
insert into public.projects(id,code,name,pm_id,start_date,deadline,planned_hours,prior_hours)
values(test.pm27('f8'),'PLAN31','Fixed budget',auth.uid(),test.week31(),test.week31()+27,100,0);
select test.ok('Assignment automatically creates plans without manual hours',public.assign_project_member(test.pm27('f8'),test.pm27('91')) is not null);
select test.ok('Single 40h employee receives exactly 100h total',
(select sum(planned_minutes)=6000 from public.project_allocation_totals(test.pm27('f8'))));
select test.ok('Week one is 40h in weekly effort',(select sum(planned_minutes)=2400 from public.project_effort_detail(test.week31(),test.week31()+6,test.pm27('f8'))));
select test.ok('Week two is 40h in weekly effort',(select sum(planned_minutes)=2400 from public.project_effort_detail(test.week31()+7,test.week31()+13,test.pm27('f8'))));
select test.ok('Week three is exactly 20h in weekly effort',(select sum(planned_minutes)=1200 from public.project_effort_detail(test.week31()+14,test.week31()+20,test.pm27('f8'))));
select test.ok('Week four is zero after budget exhausted',(select sum(planned_minutes)=0 from public.project_effort_detail(test.week31()+21,test.week31()+27,test.pm27('f8'))));
select public.assign_project_member(test.pm27('f8'),test.pm27(x)) from unnest(array['92','93','94','95']) x;
select test.ok('Five employees do not multiply fixed 100h budget',
(select planned_hours=100 from public.projects where id=test.pm27('f8')));
select test.ok('Five equal schedules receive 20h each in first week',
(select count(*)=5 and bool_and(planned_minutes=1200) from public.project_effort_detail(test.week31(),test.week31()+6,test.pm27('f8')) where team_status='Assigned'));
select test.ok('Rebalance removes prior future rows without duplication',
(select sum(planned_minutes)=6000 and count(*)=5 from public.project_allocation_totals(test.pm27('f8'))));
select public.rebalance_project_plan(test.pm27('f8'));
select test.ok('Repeated refresh stays at 100h',(select sum(planned_minutes)=6000 from public.project_allocation_totals(test.pm27('f8'))));
select public.unassign_project_member(test.pm27('f8'),test.pm27('95'));
select test.ok('Unassignment redistributes 25h to each of four people',
(select count(*)=4 and bool_and(planned_minutes=1500) from public.project_effort_detail(test.week31(),test.week31()+6,test.pm27('f8')) where team_status='Assigned'));
select public.set_project_plan_preference(test.pm27('f8'),test.pm27('91'),0,null,null,'Pause');
select test.ok('Zero custom weekly limit pauses bookings without removing membership',
(select planned_minutes=0 and team_status='Assigned' from public.project_effort_detail(test.week31(),test.week31()+6,test.pm27('f8')) where employee_id=test.pm27('91')));
select public.set_project_plan_preference(test.pm27('f8'),test.pm27('91'),null);
select test.ok('Reset restores automatic 25h allocation',
(select planned_minutes=1500 from public.project_effort_detail(test.week31(),test.week31()+6,test.pm27('f8')) where employee_id=test.pm27('91')));
-- Deadline too early (one weekday, 4 people x 8h max).
update public.projects set deadline=test.week31() where id=test.pm27('f8');
select test.ok('Short deadline schedules only 32h, does not change 100h estimate',
(select sum(planned_minutes)=1920 from public.project_allocation_totals(test.pm27('f8'))) and (select planned_hours=100 from public.projects where id=test.pm27('f8')));
select test.ok('No work planned beyond deadline',(select sum(planned_minutes)=0 from public.project_effort_detail(test.week31()+1,test.week31()+6,test.pm27('f8'))));
update public.projects set deadline=test.week31()+27 where id=test.pm27('f8');
select test.ok('Extending deadline schedules remaining effort',(select sum(planned_minutes)=6000 from public.project_allocation_totals(test.pm27('f8'))));
-- Part-time and full-time allocation share proportional to actual work capacity.
insert into public.projects(id,code,name,pm_id,start_date,deadline,planned_hours,prior_hours)
values(test.pm27('f7'),'P31MIX','Part time',auth.uid(),test.week31()+28,test.week31()+48,29,0);
select public.assign_project_member(test.pm27('f7'),test.pm27('95'));
select public.assign_project_member(test.pm27('f7'),test.pm27('96'));
select test.ok('40h and 18h schedule split 29h proportionally: 20h and 9h',
(select planned_minutes=1200 from public.project_effort_detail(test.week31()+28,test.week31()+34,test.pm27('f7')) where employee_id=test.pm27('95')) and
(select planned_minutes=540 from public.project_effort_detail(test.week31()+28,test.week31()+34,test.pm27('f7')) where employee_id=test.pm27('96')));
select public.set_project_plan_preference(test.pm27('f7'),test.pm27('95'),10);
select test.ok('Optional weekly limit cannot exceed 10h or increase fixed budget',
(select planned_minutes<=600 from public.project_effort_detail(test.week31()+28,test.week31()+34,test.pm27('f7')) where employee_id=test.pm27('95')) and
(select sum(planned_minutes)=1740 from public.project_allocation_totals(test.pm27('f7'))));
select test.err('Unrelated project cannot rebalance',$$select public.rebalance_project_plan(test.pm27('fb'))$$,'Not allowed');
select test.err('Unassigned employee cannot set planning preference',$$select public.set_project_plan_preference(test.pm27('f8'),test.pm27('96'),40)$$,'ALLOCATION_NOT_MEMBER');
select test.err('Direct raw writes blocked',$$update public.project_allocations set daily_minutes='{}' where project_id=test.pm27('f8')$$,'permission denied');
reset role; select test.logout();
select test.login(test.pm27('a1')); set role authenticated;
select test.ok('HR capacity breakdown agrees with weekly effort totals',
(select sum(allocated_minutes)=6000 from public.capacity_allocation_breakdown(test.week31(),test.week31()+6,'project',test.pm27('f8')) where project_id=test.pm27('f8')));
reset role; select test.logout();
select test.login(test.pm27('c2')); set role authenticated;
select test.ok('CHRO may refresh plan',public.can_manage_project(test.pm27('f8')));
select public.rebalance_project_plan(test.pm27('f8'));
reset role; select test.logout();
select test.login(test.pm27('c1')); set role authenticated;
select test.ok('CEO aggregate report sees same 100h total',(select planned_minutes=6000 from public.executive_project_effort(test.week31(),test.week31()+6,test.pm27('f8'))));
select test.err('CEO cannot mutate plan',$$select public.rebalance_project_plan(test.pm27('f8'))$$,'Not allowed');
reset role; select test.logout();
select test.login(test.pm27('e1')); set role authenticated;
select test.err('Employee cannot mutate plan',$$select public.rebalance_project_plan(test.pm27('f8'))$$,'Not allowed');
reset role; select test.logout();
select test.login(test.pm27('b1')); set role authenticated;
select test.err('Manager cannot mutate plan',$$select public.set_project_plan_preference(test.pm27('f8'),test.pm27('91'),40)$$,'Not allowed');
reset role; select test.logout();
select test.login(test.pm27('c4')); set role authenticated;
select test.err('Team Leader cannot mutate plan',$$select public.rebalance_project_plan(test.pm27('f8'))$$,'Not allowed');
reset role; select test.logout();
select test.login(test.pm27('c3')); set role authenticated;
select test.err('Admin cannot mutate plan',$$select public.rebalance_project_plan(test.pm27('f8'))$$,'Not allowed');
reset role; select test.logout();
-- Refresh uses effective holidays, and other-project commitments cannot be double-booked.
insert into public.holidays(holiday_date,name) values(test.week31(),'Plan31 QA holiday');
select test.login(test.pm27('d1')); set role authenticated;
select public.rebalance_project_plan(test.pm27('f8'));
select test.ok('Holiday booked zero hours',(select sum(planned_minutes)=0 from public.project_effort_detail(test.week31(),test.week31(),test.pm27('f8'))));
select test.ok('Holiday does not change fixed project estimate and team still fills budget',
(select sum(planned_minutes)=6000 from public.project_allocation_totals(test.pm27('f8'))) and (select planned_hours=100 from public.projects where id=test.pm27('f8')));
insert into public.projects(id,code,name,pm_id,start_date,deadline,planned_hours,prior_hours)
values(test.pm27('f6'),'P31CROSS','Other commitments',auth.uid(),test.week31(),test.week31()+6,100,0);
select public.assign_project_member(test.pm27('f6'),test.pm27('91'));
select test.ok('Scheduler respects already-booked capacity and holiday',
(select sum(planned_minutes)=420 from public.project_allocation_totals(test.pm27('f6'))));
select test.ok('Other project remains fixed at 100h despite unfilled plan',(select planned_hours=100 from public.projects where id=test.pm27('f6')));
update public.projects set status='archived' where id=test.pm27('f6');
select test.ok('Archive ends all future plans',(select sum(future_minutes)=0 from public.project_allocation_totals(test.pm27('f6'))));
update public.projects set status='active' where id=test.pm27('f6');
select test.ok('Reactivation automatically rebuilds future plan',(select sum(future_minutes)=420 from public.project_allocation_totals(test.pm27('f6'))));
reset role; select test.logout();
-- A historical plan and prior effort are kept and reduce future scheduling.
insert into public.projects(id,code,name,pm_id,start_date,deadline,planned_hours,prior_hours)
values(test.pm27('f5'),'P31HIST','History',test.pm27('d1'),public.org_today()-15,test.week31()+120,100,10);
insert into public.project_allocations(project_id,employee_id,from_date,to_date,hours_per_week,note)
values(test.pm27('f5'),test.pm27('95'),(public.org_today()-extract(isodow from public.org_today())::int+1)-7,(public.org_today()-extract(isodow from public.org_today())::int+1)-1,20,'Historical plan');
select test.login(test.pm27('d1')); set role authenticated;
select public.assign_project_member(test.pm27('f5'),test.pm27('95'));
select test.ok('Historical 20h plus prior 10h reserve 70h for the future',
(select sum(planned_minutes)=5400 and sum(future_minutes)=4200 from public.project_allocation_totals(test.pm27('f5'))));
select test.ok('Historical allocation remains intact',
exists(select 1 from public.project_allocations where project_id=test.pm27('f5') and note='Historical plan' and daily_minutes is null));
select test.ok('Prior work and 100h budget are preserved',(select planned_hours=100 and prior_hours=10 from public.projects where id=test.pm27('f5')));
-- Legacy RPC remains safe and still returns a generated allocation ID.
select test.ok('Old setter uses capped auto planning',public.set_project_allocation(test.pm27('f5'),test.pm27('95'),public.org_today(),test.week31()+120,10,'Legacy compatibility') is not null);
select test.ok('Legacy setter never adds extra project budget',(select sum(planned_minutes)<=5400 from public.project_allocation_totals(test.pm27('f5'))));
reset role; select test.logout();
select test.ok('Anon cannot execute planner',not has_function_privilege('anon','public.rebalance_project_plan(uuid)','execute'));
select test.ok('Private rebalance cannot be called directly',not has_function_privilege('authenticated','public._rebalance_project_plan(uuid)','execute'));
do $$ begin if exists(select 1 from test.results where not pass) then raise exception 'UPDATE 0031 assertion failed'; end if; end $$;
