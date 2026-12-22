-- Read-only check after migration 0032; safe on staging/production.
select 'queue_exists' as check_name,to_regclass('public.project_replan_queue') is not null as ok
union all select 'worker_exists',to_regprocedure('public.process_next_project_replan()') is not null
union all select 'queue_rls',coalesce((select relrowsecurity from pg_class where oid=to_regclass('public.project_replan_queue')),false)
union all select 'private_queue',not coalesce(has_table_privilege('authenticated',to_regclass('public.project_replan_queue'),'SELECT'),false)
union all select 'worker_service_only',coalesce(has_function_privilege('service_role',to_regprocedure('public.process_next_project_replan()'),'EXECUTE'),false)
  and not coalesce(has_function_privilege('authenticated',to_regprocedure('public.process_next_project_replan()'),'EXECUTE'),false)
  and not coalesce(has_function_privilege('anon',to_regprocedure('public.process_next_project_replan()'),'EXECUTE'),false)
union all select 'forecast_helper_exists',to_regprocedure('public._capacity_leave_minutes(uuid,date)') is not null
union all select 'leave_replan_trigger',exists(select 1 from pg_trigger where tgname='stla_replan_leave_request' and not tgisinternal)
union all select 'actual_replan_trigger',exists(select 1 from pg_trigger where tgname='stla_replan_actual' and not tgisinternal)
union all select 'schedule_replan_trigger',exists(select 1 from pg_trigger where tgname='stla_replan_schedule' and not tgisinternal);
