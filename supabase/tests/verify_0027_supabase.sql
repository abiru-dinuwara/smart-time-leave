-- SAFE READ-ONLY verification after applying 0027 on Supabase.
select exists(select 1 from information_schema.columns
    where table_schema='public' and table_name='project_allocations' and column_name='ended_on') as allocation_lifecycle_installed,
  to_regprocedure('public.project_effort_detail(date,date,uuid)') is not null as effort_report_installed,
  to_regprocedure('public.project_assignment_candidates(uuid,text,text,text)') is not null as candidate_search_installed,
  to_regprocedure('public.project_team_counts()') is not null as team_counts_installed,
  to_regprocedure('public.my_project_plan(date,date)') is not null as employee_plan_installed;

-- Should be zero. This returns counts only and does not modify data.
select count(*) as invalid_future_unended_plans
from public.project_allocations a
join public.projects p on p.id=a.project_id
join public.profiles e on e.id=a.employee_id
where a.to_date>=public.org_today() and a.ended_on is null and (
  p.status<>'active' or not e.active or not e.tracks_time
  or not public._has_personal_workflow(e.id)
  or (p.pm_id is distinct from e.id and not exists(
    select 1 from public.project_members m where m.project_id=p.id and m.employee_id=e.id and m.active)));

select not has_function_privilege('anon','public.project_effort_detail(date,date,uuid)','execute')
  and not has_function_privilege('anon','public.project_assignment_candidates(uuid,text,text,text)','execute')
  and not has_function_privilege('anon','public.project_team_counts()','execute')
  and not has_function_privilege('anon','public.my_project_plan(date,date)','execute') as anonymous_rpc_access_closed;
