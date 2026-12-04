-- =====================================================================
-- Verify UPDATE 0010 on your Supabase project.
-- SAFE: read-only. It changes nothing.
-- Supabase -> SQL Editor -> New query -> paste this whole file -> Run.
-- Every row should show ok = true. Rows in area "review" list people or
-- requests an operator must look at (ok = false means: action needed).
-- =====================================================================
with checks(area, check_name, ok, detail) as (
  select 'schema', 'Role value ' || r, exists (select 1 from pg_enum e join pg_type t on t.oid = e.enumtypid
                                               where t.typname = 'app_role' and e.enumlabel = r), ''
  from unnest(array['employee', 'leader', 'pm', 'manager', 'hr', 'chro', 'ceo', 'admin']) r

  union all
  select 'schema', 'Only Leadership is retired',
         coalesce((select pg_get_constraintdef(oid) not like '%admin%' and pg_get_constraintdef(oid) like '%leadership%'
                   from pg_constraint where conname = 'profiles_retired_roles_chk'), false), ''
  union all
  select 'schema', 'Constraint ' || c, exists (select 1 from pg_constraint where conname = c), ''
  from unnest(array['profiles_exempt_no_time_chk', 'profiles_exempt_no_approver_chk',
                    'leave_requests_route_chk', 'daily_timesheets_route_chk', 'lcr_route_chk']) c
  union all
  select 'schema', 'Old CEO-only constraints replaced',
         not exists (select 1 from pg_constraint where conname in ('profiles_ceo_no_time_chk', 'profiles_ceo_no_approver_chk')), ''
  union all
  select 'schema', 'Column leave_requests.edit_until',
         exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'leave_requests' and column_name = 'edit_until'), ''
  union all
  select 'schema', 'Trigger ' || t, exists (select 1 from pg_trigger where tgname = t and not tgisinternal), ''
  from unnest(array['profiles_hierarchy', 'profiles_reconcile', 'profiles_protect_last_admin', 'audit_logs_immutable',
                    'leave_00_no_delete', 'leave_00_personal_guard', 'time_entries_00_personal_guard',
                    'daily_timesheets_00_personal_guard']) t
  union all
  select 'schema', 'Function ' || f, to_regprocedure(f) is not null, ''
  from unnest(array['public.is_active_admin()', 'public.leave_request_editable(uuid)',
                    'public.decide_leave(uuid,text,text,jsonb)', 'public.operator_provision_admin(text,text,boolean,text)',
                    'public.operator_allow_signup(text,text,interval)', 'public.admin_provisioning_preflight(text)',
                    'public.admin_record_account_created(uuid,text)', 'public.admin_approver_impact()']) f

  union all
  select 'security', 'No DELETE policy on leave_requests',
         not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'leave_requests' and cmd = 'DELETE'), ''
  union all
  select 'security', 'App users have no DELETE privilege on leave_requests',
         not has_table_privilege('authenticated', 'public.leave_requests', 'delete'), ''
  union all
  select 'security', 'App users cannot write audit_logs',
         not has_table_privilege('authenticated', 'public.audit_logs', 'insert')
         and not has_table_privilege('authenticated', 'public.audit_logs', 'update')
         and not has_table_privilege('authenticated', 'public.audit_logs', 'delete'), ''
  union all
  select 'security', 'App users cannot write the submission deadline',
         not has_column_privilege('authenticated', 'public.leave_requests', 'edit_until', 'update')
         and not has_column_privilege('authenticated', 'public.leave_requests', 'last_submitted_at', 'update'), ''
  union all
  select 'security', 'Policy ' || p || ' references the admin role',
         coalesce((select qual like '%admin%' from pg_policies where schemaname = 'public' and policyname = p), false), ''
  from unnest(array['settings_admin', 'profiles_update', 'audit_read']) p
  union all
  select 'security', 'CEO has no account-management policy',
         coalesce((select qual not like '%ceo%' from pg_policies where schemaname = 'public' and policyname = 'profiles_update'), false), ''
  union all
  select 'security', 'App users cannot run operator provisioning',
         not has_function_privilege('authenticated', 'public.operator_provision_admin(text,text,boolean,text)', 'execute')
         and not has_function_privilege('authenticated', 'public.operator_allow_signup(text,text,interval)', 'execute')
         and not has_function_privilege('authenticated', 'public.operator_set_role(uuid,public.app_role,uuid,text)', 'execute'), ''
  union all
  select 'security', 'Anonymous visitors cannot call the new functions',
         not has_function_privilege('anon', 'public.decide_leave(uuid,text,text,jsonb)', 'execute')
         and not has_function_privilege('anon', 'public.leave_request_editable(uuid)', 'execute')
         and not has_function_privilege('anon', 'public.admin_record_account_created(uuid,text)', 'execute'), ''
  union all
  select 'security', 'Sign-up allowance table is private',
         coalesce((select relrowsecurity from pg_class where oid = to_regclass('public.signup_provisioning_allowance')), false)
         and not has_table_privilege('authenticated', 'public.signup_provisioning_allowance', 'select'), ''
  union all
  select 'security', 'New sign-ups become Employees',
         pg_get_functiondef('public.handle_new_user()'::regprocedure) not like '%''admin''%', ''

  union all
  select 'data', 'No profile holds the retired Leadership role', not exists (select 1 from public.profiles where role::text = 'leadership'), ''
  union all
  select 'data', 'At least one active System Administrator', exists (select 1 from public.profiles where role = 'admin' and active),
         coalesce((select string_agg(full_name || ' <' || email || '>', ', ') from public.profiles where role = 'admin' and active),
                  'none yet — provision admin@gmail.com (docs/UPDATE-0010.md)')
  union all
  select 'data', 'Primary administrator admin@gmail.com', exists (select 1 from public.profiles where lower(email) = 'admin@gmail.com' and role = 'admin' and active),
         coalesce((select role::text || case when active then ', active' else ', inactive' end from public.profiles where lower(email) = 'admin@gmail.com'), 'not provisioned')
  union all
  select 'data', 'Every admin profile is linked to an Auth account',
         not exists (select 1 from public.profiles p where p.role = 'admin' and not exists (select 1 from auth.users u where u.id = p.id)), ''
  union all
  select 'data', 'At least one active CEO', exists (select 1 from public.profiles where role = 'ceo' and active),
         (select string_agg(full_name, ', ') from public.profiles where role = 'ceo' and active)
  union all
  select 'data', 'No CEO or Admin tracks time or has an approver',
         not exists (select 1 from public.profiles where role in ('ceo', 'admin') and (tracks_time or manager_id is not null)), ''
  union all
  select 'data', 'Pending leave has a database deadline',
         not exists (select 1 from public.leave_requests where status = 'pending' and edit_until is null), ''

  union all
  select 'review', i.issue || ': ' || i.full_name, false, coalesce(i.request_kind || ' — ', '') || i.detail
  from public.approval_routing_issues() i
)
select area, check_name, ok, detail from checks order by ok, area, check_name;
