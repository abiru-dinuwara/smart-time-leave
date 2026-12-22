-- =====================================================================
-- Verify UPDATE 0012 on your Supabase project.
-- SAFE: read-only. It changes nothing (one SELECT; no functions are created).
-- Supabase -> SQL Editor -> New query -> paste this whole file -> Run.
--
-- BEFORE applying 0012: run it as a preflight. Every "prerequisite" row must
--   be true. "schema 0012" rows are expected to be false (not applied yet).
--   The "projects" rows tell you which project-visibility variant you have.
-- AFTER applying 0012: every "prerequisite" and "schema 0012" row must be true.
-- =====================================================================
with checks(area, check_name, ok, detail) as (
  select 'prerequisite', '0011 is applied',
         to_regclass('public.leave_consumption') is not null
         and to_regprocedure('public.decide_leave(uuid,text,text,integer)') is not null,
         'If false: apply 0011_qa_validation_integrity.sql first (0012 stops otherwise)'
  union all
  select 'prerequisite', '0011 impact helpers present (needed by Policies & Holidays)',
         to_regprocedure('public.leave_policy_impact(jsonb)') is not null
         and to_regprocedure('public.schedule_change_impact(uuid,date)') is not null
         and to_regprocedure('public.holiday_change_impact(date[])') is not null,
         'If false, saving leave policies / schedules / holidays fails in the app (BUG-003)'
  union all
  select 'prerequisite', 'Row level security enabled on every public table',
         not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
                     where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity), ''

  -- ------------------------------------------------------------------ projects (BUG-001)
  union all
  select 'projects', 'Five-day project visibility installed (can_read_project exists)',
         to_regprocedure('public.can_read_project(uuid)') is not null,
         'true = 0006_five_day was applied; this is the variant where PMs could not create projects'
  union all
  select 'projects', 'projects_read policy',
         true,
         coalesce((select pg_get_expr(polqual, polrelid) from pg_policy
                   where polrelid = 'public.projects'::regclass and polname = 'projects_read'), 'missing')
  union all
  select 'projects', 'PM project creation can return the new row',
         coalesce((select pg_get_expr(polqual, polrelid) !~ 'can_read_project'
                          or pg_get_expr(polqual, polrelid) ~ 'pm_id = auth\.uid\(\)'
                   from pg_policy where polrelid = 'public.projects'::regclass and polname = 'projects_read'), false),
         'false before 0012 on five-day installations = BUG-001'
  union all
  select 'projects', 'projects_insert still requires the PM to own the project',
         coalesce((select pg_get_expr(polwithcheck, polrelid) ~ 'pm_id = auth\.uid\(\)'
                   from pg_policy where polrelid = 'public.projects'::regclass and polname = 'projects_insert'), false), ''

  -- ------------------------------------------------------------------ after 0012
  union all
  select 'schema 0012', 'Function ' || f, to_regprocedure(f) is not null, ''
  from unnest(array['public.set_employee_schedule(uuid,date,smallint[],integer,integer,integer,integer,text,boolean)',
                    'public.add_holiday(date,text,text,boolean)',
                    'public.remove_holiday(uuid,text,boolean)',
                    'public._require_correction_reason(text)']) f
  union all
  select 'schema 0012', 'Old 8-argument set_employee_schedule removed',
         to_regprocedure('public.set_employee_schedule(uuid,date,smallint[],integer,integer,integer,integer,text)') is null,
         'If false after 0012, the app (0012 build) and database are out of step'
  union all
  select 'schema 0012', 'Trigger holidays_history_guard',
         exists (select 1 from pg_trigger where tgname = 'holidays_history_guard' and not tgisinternal), ''
  union all
  select 'schema 0012', 'can_read_project no longer names the retired Leadership role',
         to_regprocedure('public.can_read_project(uuid)') is null
         or (select prosrc !~ 'leadership' from pg_proc where oid = to_regprocedure('public.can_read_project(uuid)')),
         'Only relevant to five-day installations'
  union all
  select 'schema 0012', 'Legacy five-day RPCs not executable by signed-in users',
         not exists (select 1 from unnest(array['public.timesheet_calendar(date,date,uuid)', 'public.team_frozen_days(integer)',
                                               'public.reopen_timesheet_day(uuid,date,text)']) f
                     where to_regprocedure(f) is not null and has_function_privilege('authenticated', to_regprocedure(f), 'execute')),
         'Only relevant to five-day installations'
  union all
  select 'schema 0012', 'anon cannot execute the new functions',
         coalesce(not has_function_privilege('anon', to_regprocedure('public.add_holiday(date,text,text,boolean)'), 'execute')
              and not has_function_privilege('anon', to_regprocedure('public.remove_holiday(uuid,text,boolean)'), 'execute'), false), ''

  -- ------------------------------------------------------------------ informational
  union all
  select 'info', 'Holidays dated before today (only changed via audited correction after 0012)', true,
         (select count(*)::text from public.holidays where holiday_date < (now() at time zone coalesce((select timezone from public.org_settings limit 1), 'UTC'))::date)
  union all
  select 'info', 'Historical schedule corrections recorded since 0012', true,
         (select count(*)::text from public.audit_logs where action = 'Employee schedule set (historical correction)' and detail like '%reason:%')
)
select area, check_name, ok, detail from checks
order by case area when 'prerequisite' then 1 when 'projects' then 2 when 'schema 0012' then 3 else 4 end, check_name;
