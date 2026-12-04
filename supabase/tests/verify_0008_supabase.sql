-- =====================================================================
-- Verify UPDATE 0008 (migrations 0008 + 0009) on your Supabase project.
-- SAFE: read-only. It changes nothing.
-- Supabase -> SQL Editor -> New query -> paste this whole file -> Run.
-- Every row should show ok = true. Rows in area "review" list people or
-- requests an operator must look at (ok = false means: action needed).
-- =====================================================================
with checks(area, check_name, ok, detail) as (
  select 'schema', 'Role value ' || r, exists (select 1 from pg_enum e join pg_type t on t.oid = e.enumtypid
                                               where t.typname = 'app_role' and e.enumlabel = r), ''
  from unnest(array['employee', 'leader', 'pm', 'manager', 'hr', 'chro', 'ceo']) r

  union all
  select 'schema', 'Constraint ' || c, exists (select 1 from pg_constraint where conname = c), ''
  from unnest(array['profiles_retired_roles_chk', 'profiles_ceo_no_time_chk', 'profiles_ceo_no_approver_chk',
                    'leave_requests_route_chk', 'daily_timesheets_route_chk', 'lcr_route_chk']) c

  union all
  select 'schema', 'Trigger ' || t, exists (select 1 from pg_trigger where tgname = t and not tgisinternal), ''
  from unnest(array['profiles_hierarchy', 'profiles_reconcile', 'time_entries_00_personal_guard',
                    'daily_timesheets_00_personal_guard', 'leave_00_personal_guard']) t

  union all
  select 'schema', 'Function ' || f, to_regprocedure(f) is not null, ''
  from unnest(array['public._assigned_approver(uuid)', 'public._required_approver_role(public.app_role)',
                    'public.approval_routing_issues()', 'public.operator_set_role(uuid,public.app_role,uuid,text)']) f

  union all
  select 'security', 'role_migration_plan has RLS on and is not readable by app users',
         coalesce((select relrowsecurity from pg_class where oid = to_regclass('public.role_migration_plan')), false)
         and not has_table_privilege('authenticated', 'public.role_migration_plan', 'select'), ''
  union all
  select 'security', 'App users cannot run operator_set_role',
         not has_function_privilege('authenticated', 'public.operator_set_role(uuid,public.app_role,uuid,text)', 'execute'), ''
  union all
  select 'security', 'New sign-ups become Employees',
         pg_get_functiondef('public.handle_new_user()'::regprocedure) not like '%''admin''%', ''

  union all
  select 'data', 'No profile holds a retired role', not exists (select 1 from public.profiles where role::text in ('leadership', 'admin')), ''
  union all
  select 'data', 'Every unapplied mapping row was applied',
         not exists (select 1 from public.role_migration_plan where applied_at is null), ''
  union all
  select 'data', 'At least one active CEO', exists (select 1 from public.profiles where role = 'ceo' and active),
         (select string_agg(full_name, ', ') from public.profiles where role = 'ceo' and active)
  union all
  select 'data', 'No CEO tracks time or has an approver',
         not exists (select 1 from public.profiles where role = 'ceo' and (tracks_time or manager_id is not null)), ''
  union all
  select 'data', 'No actionable request on the retired HR route',
         not exists (select 1 from public.leave_requests where status = 'pending' and approval_route = 'hr')
         and not exists (select 1 from public.daily_timesheets where status = 'submitted' and approval_route = 'hr')
         and not exists (select 1 from public.leave_cancellation_requests where status = 'pending' and approval_route = 'hr'), ''

  union all
  select 'review', i.issue || ': ' || i.full_name, false, coalesce(i.request_kind || ' — ', '') || i.detail
  from public.approval_routing_issues() i
)
select area, check_name, ok, detail from checks order by ok, area, check_name;
