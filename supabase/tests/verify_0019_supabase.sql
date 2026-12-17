-- READ-ONLY checks for UPDATE 0019. Changes nothing. Run in the Supabase SQL Editor.
-- Before applying 0019: "prerequisites" must be all true and "already applied" must be false.
-- After applying 0019: every row of "after" must be true.
select 'prerequisites' as stage, 
       to_regclass('public.project_milestones') is not null as update_0018_applied,
       to_regprocedure('public._can_log_to_project(uuid,uuid)') is not null as project_rule_present,
       to_regprocedure('public._lock_worktime(uuid)') is not null as time_lock_present,
       exists (select 1 from pg_roles where rolname = 'service_role') as service_role_present,
       to_regclass('public.calendar_connections') is not null as "already applied (must be false before)";

select 'after' as stage,
  (select count(*) = 4 from pg_class where oid in (
      to_regclass('public.calendar_connections'), to_regclass('public.calendar_connection_secrets'),
      to_regclass('public.calendar_oauth_transactions'), to_regclass('public.timesheet_suggestions')) and relrowsecurity) as rls_on_all_four,
  not has_table_privilege('authenticated', 'public.calendar_connection_secrets', 'select') as browsers_cannot_read_tokens,
  not has_table_privilege('authenticated', 'public.calendar_oauth_transactions', 'select') as browsers_cannot_read_oauth_state,
  not has_function_privilege('authenticated', 'public.calendar_tokens_get(uuid,text)', 'execute') as token_function_server_only,
  has_function_privilege('authenticated', 'public.accept_timesheet_suggestion(uuid,uuid,text,text,time,time,int,text)', 'execute') as employees_can_accept,
  (select count(*) from public.calendar_connections) as connections_now,
  (select count(*) from public.time_entries) as time_entries_untouched_count;
