-- Read-only deployment checks. Safe to run in the Supabase SQL Editor.
select 'Draft-only acceptance guard' as check_name,
  coalesce(position('SUGGESTION_DRAFT_REQUIRED' in pg_get_functiondef(to_regprocedure('public.accept_timesheet_suggestion(uuid,uuid,text,text,time,time,int,text)'))) > 0,false) as ready
union all
select 'Google import checks the connection',
  coalesce(position('SUGGESTION_CONNECTION_CHANGED' in pg_get_functiondef(to_regprocedure('public.sync_timesheet_suggestions(uuid,text,text,date,jsonb)'))) > 0,false)
union all
select 'Jira import checks the connection',
  coalesce(position('SUGGESTION_CONNECTION_CHANGED' in pg_get_functiondef(to_regprocedure('public.sync_jira_suggestions(uuid,text,date,jsonb)'))) > 0,false)
union all
select 'Google disconnect serialises with imports',
  coalesce(position('stl:suggestions:' in pg_get_functiondef(to_regprocedure('public.calendar_connection_remove(uuid,text)'))) > 0,false)
union all
select 'Jira disconnect serialises with imports',
  coalesce(position('stl:suggestions:' in pg_get_functiondef(to_regprocedure('public.integration_connection_remove(uuid,text)'))) > 0,false);

select p.oid::regprocedure as function_name,
  has_function_privilege('anon',p.oid,'execute') as anon_execute,
  has_function_privilege('authenticated',p.oid,'execute') as employee_execute,
  has_function_privilege('service_role',p.oid,'execute') as server_execute
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='public' and p.proname in ('accept_timesheet_suggestion','sync_timesheet_suggestions',
  'sync_jira_suggestions','calendar_connection_remove','integration_connection_remove')
order by p.proname;
-- Expected: all five ready=true; anon_execute=false everywhere; employee_execute=true
-- only for accept_timesheet_suggestion; server_execute=true for import/disconnect functions.
