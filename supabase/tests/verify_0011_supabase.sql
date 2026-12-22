-- =====================================================================
-- Verify UPDATE 0011 on your Supabase project.
-- SAFE: read-only. It changes nothing (one SELECT; no functions are created).
-- Supabase -> SQL Editor -> New query -> paste this whole file -> Run.
--
-- BEFORE applying 0011: run it as a preflight. Rows in area "schema 0011"
--   are expected to be false (not applied yet). Rows in area "data" that are
--   false list legacy records 0011 will NOT constrain (it skips those CHECK
--   constraints and reports them) — review them, but they do not block 0011.
-- AFTER applying 0011: every "schema 0011" row must be true. "review" rows
--   (ok = false) list records an operator should look at.
-- =====================================================================
with checks(area, check_name, ok, detail) as (
  select 'prerequisite', '0010 is applied',
         to_regprocedure('public.leave_request_editable(uuid)') is not null
         and to_regprocedure('public.operator_provision_admin(text,text,boolean,text)') is not null, ''
  union all
  select 'prerequisite', 'Eight active roles + retired Leadership',
         (select count(*) from pg_enum e join pg_type t on t.oid = e.enumtypid where t.typname = 'app_role') = 9, ''
  union all
  select 'prerequisite', 'Primary System Administrator present and active',
         exists (select 1 from public.profiles where lower(email) = 'admin@gmail.com' and role = 'admin' and active),
         'Not created or changed by 0011'

  -- ------------------------------------------------------------------ after 0011
  union all
  select 'schema 0011', 'Table leave_consumption', to_regclass('public.leave_consumption') is not null, ''
  union all
  select 'schema 0011', 'Column ' || c, exists (select 1 from information_schema.columns
                                                where table_schema = 'public' and table_name || '.' || column_name = c), ''
  from unnest(array['leave_requests.revision', 'daily_timesheets.revision']) c
  union all
  select 'schema 0011', 'Function ' || f, to_regprocedure(f) is not null, ''
  from unnest(array['public.decide_leave(uuid,text,text,integer)',
                    'public.decide_timesheet_day(uuid,date,text,text,integer)',
                    'public.leave_request_preview(leave_type,date,date,text,uuid)',
                    'public.employee_leave_days(uuid,date,date,text,integer)',
                    'public.person_days(uuid,date,date)',
                    'public.my_approver()', 'public.admin_email_in_use(text)', 'public.admin_account_impacts()',
                    'public.leave_policy_impact(jsonb)', 'public.holiday_change_impact(date[])',
                    'public.schedule_change_impact(uuid,date)', 'public.leave_schedule_drift()',
                    'public.qa_0011_preflight()', 'public.operator_correct_leave_consumption(uuid,integer,numeric,text)']) f
  union all
  select 'schema 0011', 'Old decision signatures removed',
         to_regprocedure('public.decide_leave(uuid,text,text,jsonb)') is null
         and to_regprocedure('public.decide_timesheet_day(uuid,date,text,text)') is null,
         'If false after 0011, the app (0011 build) and database are out of step'
  union all
  select 'schema 0011', 'Trigger ' || t, exists (select 1 from pg_trigger where tgname = t and not tgisinternal), ''
  from unnest(array['leave_zz_consumption', 'leave_consumption_guard', 'time_entries_zz_revision',
                    'holidays_validate', 'projects_validate', 'profiles_text', 'leave_policies_validate']) t
  union all
  select 'schema 0011', 'Per-person helpers closed to app users',
         to_regclass('public.leave_consumption') is not null
         and not has_function_privilege('authenticated', 'public.employee_leave_minutes(uuid,date)', 'execute')
         and not has_function_privilege('authenticated', 'public.employee_working_minutes(uuid,date)', 'execute'), ''
  union all
  select 'schema 0011', 'RLS enabled on every public table',
         not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
                     where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity),
         (select string_agg(c.relname, ', ') from pg_class c join pg_namespace n on n.oid = c.relnamespace
          where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity)
  union all
  select 'schema 0011', 'Constraint ' || c || ' (skipped when legacy rows violate it — see "data")',
         exists (select 1 from pg_constraint where conname = c), ''
  from unnest(array['time_entries_task_len_chk', 'time_entries_description_len_chk', 'time_entries_break_max_chk',
                    'leave_requests_reason_len_chk', 'leave_requests_note_len_chk', 'lcr_reason_len_chk', 'lcr_note_len_chk',
                    'daily_timesheets_note_len_chk', 'tlc_note_len_chk', 'projects_name_chk', 'projects_description_len_chk',
                    'projects_dates_chk', 'org_settings_name_chk', 'holidays_name_chk', 'leave_policies_note_len_chk', 'ews_note_len_chk']) c

  -- ------------------------------------------------------------------ data (before or after)
  union all
  select 'data', 'Time entries within limits (task 200, description 1000, break 600)',
         not exists (select 1 from public.time_entries where char_length(task) > 200 or char_length(description) > 1000 or break_min > 600),
         (select count(*)::text || ' entr(ies)' from public.time_entries where char_length(task) > 200 or char_length(description) > 1000 or break_min > 600)
  union all
  select 'data', 'Leave text within limits (reason 1000, note 500)',
         not exists (select 1 from public.leave_requests where char_length(reason) > 1000 or char_length(coalesce(decision_note, '')) > 500), ''
  union all
  select 'data', 'Project names present, <= 120 characters; deadlines not before start',
         not exists (select 1 from public.projects where btrim(name) = '' or char_length(name) > 120
                     or (start_date is not null and deadline is not null and deadline < start_date)),
         (select string_agg(code, ', ') from public.projects where btrim(name) = '' or char_length(name) > 120
            or (start_date is not null and deadline is not null and deadline < start_date))
  union all
  select 'data', 'No duplicate emails (case-insensitive)',
         not exists (select 1 from public.profiles group by lower(btrim(email)) having count(*) > 1),
         (select string_agg(e, ', ') from (select lower(btrim(email)) e from public.profiles group by 1 having count(*) > 1) d)
  union all
  select 'data', 'Organisation name present', (select btrim(org_name) <> '' and char_length(org_name) <= 120 from public.org_settings where id), ''
  union all
  select 'data', 'No personal schedule on CEO / System Administrator accounts',
         not exists (select 1 from public.employee_work_schedules e join public.profiles p on p.id = e.user_id where p.role in ('ceo', 'admin')), ''

  -- ------------------------------------------------------------------ review (operator follow-up)
  union all
  select 'review', 'Open work/leave conflict on ' || c.work_date, false, p.full_name
  from public.time_leave_conflicts c join public.profiles p on p.id = c.user_id where c.status = 'open'
  union all
  select 'review', 'Routing: ' || i.issue || ': ' || i.full_name, false, coalesce(i.request_kind || ' — ', '') || i.detail
  from public.approval_routing_issues() i
)
select area, check_name, ok, detail from checks order by ok, area, check_name;
