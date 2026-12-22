-- Local database only; fixture data from 109 and 111.
do $$ begin if to_regclass('test.results') is null or exists(select 1 from pg_roles where rolname in ('supabase_admin','supabase_auth_admin')) then raise exception 'Local database only.'; end if; end $$;
truncate test.results;
select test.logout();
update public.profiles set active=true,tracks_time=true where id=test.pm27('e2');
select test.login(test.pm27('d1')); set role authenticated;
insert into public.projects(id,code,name,pm_id,start_date,deadline,planned_hours,prior_hours)
values(test.pm27('f9'),'PLAN30','Reconciliation',auth.uid(),public.org_today(),test.week27()+20,100,10);
select public.assign_project_member(test.pm27('f9'),test.pm27('e1'));
select public.assign_project_member(test.pm27('f9'),test.pm27('e2'));
select public.set_project_allocation(test.pm27('f9'),test.pm27('e1'),test.week27(),test.week27()+13,20);
select public.set_project_allocation(test.pm27('f9'),test.pm27('e2'),test.week27(),test.week27()+13,9);
select test.ok('Entire future plan equals 58h, even outside displayed week',
(select sum(planned_minutes)=3480 and sum(future_minutes)=3480 and count(*)=2 from public.project_allocation_totals(test.pm27('f9'))));
select test.ok('Current week stays zero, independently of total allocation',
(select sum(planned_minutes)=0 from public.project_effort_detail(public.org_today()-extract(isodow from public.org_today())::int+1,public.org_today()-extract(isodow from public.org_today())::int+7,test.pm27('f9'))));
select test.ok('Effort report matches full allocation range',
(select sum(planned_minutes)=3480 from public.project_effort_detail(test.week27(),test.week27()+13,test.pm27('f9'))));
select test.ok('Full-time schedule is 8h per day',
(select scheduled_minutes=4800 and working_days=10 from public.project_allocation_totals(test.pm27('f9')) where employee_id=test.pm27('e1')));
select test.ok('Part-time schedule is 6h per day',
(select scheduled_minutes=2160 and working_days=6 from public.project_allocation_totals(test.pm27('f9')) where employee_id=test.pm27('e2')));
select test.ok('PM cannot see approved leave availability via allocation totals',
(select bool_and(available_minutes is null) from public.project_allocation_totals(test.pm27('f9'))));
select test.ok('Budget and prior effort unchanged',
(select planned_hours=100 and prior_hours=10 from public.projects where id=test.pm27('f9')));
select test.err('Unrelated project denied',$$select * from public.project_allocation_totals(test.pm27('fb'))$$,'Not allowed');
select test.ok('All-project call hides unrelated projects',not exists(select 1 from public.project_allocation_totals() where project_id=test.pm27('fb')));
select public.set_project_allocation(test.pm27('f9'),test.pm27('e1'),test.week27(),test.week27()+13,25,'Edit',(select id from public.project_allocations where project_id=test.pm27('f9') and employee_id=test.pm27('e1')));
select test.ok('Edited hours replace old allocation without new row',
(select count(*)=2 and sum(planned_minutes)=4080 from public.project_allocation_totals(test.pm27('f9'))));
select test.ok('Editing plan leaves fixed budget unchanged',(select planned_hours=100 from public.projects where id=test.pm27('f9')));
reset role; select test.logout();
select test.login(test.pm27('a1')); set role authenticated;
select test.ok('HR capacity breakdown matches selected project total',
(select sum(allocated_minutes)=4080 from public.capacity_allocation_breakdown(test.week27(),test.week27()+13,'project',test.pm27('f9')) where project_id=test.pm27('f9')));
select test.ok('HR can see gross availability',(select bool_and(available_minutes<=scheduled_minutes and available_minutes is not null) from public.project_allocation_totals(test.pm27('f9'))));
reset role; select test.logout();
select test.login(test.pm27('c2')); set role authenticated;
select test.ok('CHRO can see identical totals',(select sum(planned_minutes)=4080 from public.project_allocation_totals(test.pm27('f9'))));
reset role; select test.logout();
select test.login(test.pm27('b1')); set role authenticated;
select test.err('Manager denied raw project allocation totals',$$select * from public.project_allocation_totals()$$,'Not allowed');
reset role; select test.logout();
select test.login(test.pm27('e1')); set role authenticated;
select test.err('Employee denied raw allocation totals',$$select * from public.project_allocation_totals(test.pm27('f9'))$$,'Not allowed');
reset role; select test.logout();
select test.login(test.pm27('c1')); set role authenticated;
select test.err('CEO denied personal allocation totals',$$select * from public.project_allocation_totals()$$,'Not allowed');
reset role; select test.logout();
select test.login(test.pm27('c3')); set role authenticated;
select test.err('Admin denied personal allocation totals',$$select * from public.project_allocation_totals()$$,'Not allowed');
reset role; select test.logout();
select test.login(test.pm27('c4')); set role authenticated;
select test.err('Team Leader denied personal allocation totals',$$select * from public.project_allocation_totals()$$,'Not allowed');
reset role; select test.logout();
-- Holiday and ended-plan reconciliation.
insert into public.holidays(holiday_date,name) values(test.week27(),'Plan QA holiday');
select test.login(test.pm27('a1')); set role authenticated;
select test.ok('Holiday removes only scheduled daily allocation (5h + 3h)',
(select sum(planned_minutes)=3600 from public.project_allocation_totals(test.pm27('f9'))));
select test.ok('Holiday totals agree with capacity breakdown',
(select sum(allocated_minutes)=3600 from public.capacity_allocation_breakdown(test.week27(),test.week27()+13,'project',test.pm27('f9')) where project_id=test.pm27('f9')));
reset role; select test.logout();
select test.login(test.pm27('d1')); set role authenticated;
select test.ok('Future allocation can be ended',(select public.remove_project_allocation(id) from public.project_allocations where project_id=test.pm27('f9') and employee_id=test.pm27('e2')));
select test.ok('Ended future plan contributes no remaining allocation',
(select planned_minutes=0 and future_minutes=0 from public.project_allocation_totals(test.pm27('f9')) where employee_id=test.pm27('e2')));
select test.ok('Remaining plan retains 45h with holiday; fixed budget remains 100h',
(select sum(planned_minutes)=2700 from public.project_allocation_totals(test.pm27('f9'))) and (select planned_hours=100 from public.projects where id=test.pm27('f9')));
reset role; select test.logout();
select test.ok('Anon cannot execute totals',not has_function_privilege('anon','public.project_allocation_totals(uuid)','execute'));
select test.ok('Authenticated cannot directly execute private daily helper',not has_function_privilege('authenticated','public._plan_day_minutes(numeric,smallint[],date)','execute'));
do $$ begin if exists(select 1 from test.results where not pass) then raise exception 'UPDATE 0030 assertion failed'; end if; end $$;
