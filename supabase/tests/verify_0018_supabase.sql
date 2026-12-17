-- =====================================================================
-- Verify UPDATE 0018 on your Supabase project.
-- SAFE: read-only. It changes nothing (one SELECT; no functions are created).
-- Supabase -> SQL Editor -> New query -> paste this whole file -> Run.
--
-- BEFORE applying 0018: run it as a preflight. Every "prerequisite" row must
--   be true. "schema 0018" rows are expected to be false (not applied yet).
-- AFTER applying 0018: every "prerequisite" and "schema 0018" row must be true.
-- =====================================================================
with checks(area, check_name, ok, detail) as (
  select 'prerequisite', '0014 is applied (profile privacy helper present)',
         to_regprocedure('public._profile_visible(uuid)') is not null,
         'If false: apply 0014_privacy_notifications_working_days.sql first (0018 stops otherwise)'
  union all
  select 'prerequisite', 'leave_request_preview exists (0011)',
         to_regprocedure('public.leave_request_preview(public.leave_type,date,date,text,uuid)') is not null, ''
  union all
  select 'prerequisite', 'Row level security enabled on every public table',
         not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
                     where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity), ''

  union all
  select 'schema 0018', 'Function leave_assist_calendar(integer)', to_regprocedure('public.leave_assist_calendar(integer)') is not null, ''
  union all
  select 'schema 0018', 'Function can_edit_project_plan(uuid)', to_regprocedure('public.can_edit_project_plan(uuid)') is not null, ''
  union all
  select 'schema 0018', 'Table project_milestones', to_regclass('public.project_milestones') is not null, ''
  union all
  select 'schema 0018', 'Row level security on project_milestones',
         coalesce((select relrowsecurity from pg_class where oid = to_regclass('public.project_milestones')), false), ''
  union all
  select 'schema 0018', 'Policy ' || p,
         coalesce((select count(*) = 1 from pg_policy where polrelid = to_regclass('public.project_milestones') and polname = p), false), ''
  from unnest(array['pms_read', 'pms_insert', 'pms_update', 'pms_delete']) p
  union all
  select 'schema 0018', 'anon has no access to milestones or the calendar',
         coalesce(not has_table_privilege('anon', to_regclass('public.project_milestones'), 'select')
              and not has_function_privilege('anon', to_regprocedure('public.leave_assist_calendar(integer)'), 'execute'), false), ''
  union all
  select 'schema 0018', 'Signed-in users cannot rewrite created_by or project_id of a milestone',
         coalesce(not has_column_privilege('authenticated', to_regclass('public.project_milestones'), 'created_by', 'update')
              and not has_column_privilege('authenticated', to_regclass('public.project_milestones'), 'project_id', 'update'), false), ''

  union all
  select 'info', 'Projects with a deadline (unchanged by 0018)', true, (select count(*)::text from public.projects where deadline is not null)
  union all
  select 'info', 'Milestones entered so far', true,
         case when to_regclass('public.project_milestones') is null then 'table not created yet'
              else (select count(*)::text from public.project_milestones) end
)
select area, check_name, ok, detail from checks
order by case area when 'prerequisite' then 1 when 'schema 0018' then 2 else 3 end, check_name;
