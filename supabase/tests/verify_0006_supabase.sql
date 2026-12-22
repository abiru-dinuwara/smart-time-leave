-- =====================================================================
-- Verify migration 0006 on your Supabase project.
-- SAFE: read-only. It changes nothing.
-- Supabase -> SQL Editor -> New query -> paste this whole file -> Run.
-- Every row should show ok = true (rows marked "info" are just facts to check).
-- =====================================================================
with checks(area, check_name, ok, detail) as (
  -- ---------- working-schedule columns added by 0006
  select 'schema', 'Column ' || c.t || '.' || c.col,
         exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = c.t and column_name = c.col), ''
  from (values ('org_settings','work_days'), ('org_settings','day_start_min'), ('org_settings','break_start_min'),
               ('org_settings','break_end_min'), ('org_settings','day_end_min'), ('org_settings','timesheet_backdate_days')) c(t, col)

  -- ---------- new tables
  union all
  select 'schema', 'Table ' || t.name || ' exists', to_regclass('public.' || t.name) is not null, ''
  from (values ('employee_work_schedules'), ('leave_time_records'), ('time_leave_conflicts'),
               ('time_leave_conflict_entries'), ('leave_cancellation_requests')) t(name)

  -- ---------- row level security is ON for every new table
  union all
  select 'security', t.name || ' has row level security on',
         coalesce((select relrowsecurity from pg_class where oid = to_regclass('public.' || t.name)), false), ''
  from (values ('employee_work_schedules'), ('leave_time_records'), ('time_leave_conflicts'),
               ('time_leave_conflict_entries'), ('leave_cancellation_requests')) t(name)

  -- ---------- each new table has its read policy
  union all
  select 'security', 'Read policy ' || p.pol || ' on ' || p.tbl,
         exists (select 1 from pg_policies where schemaname = 'public' and tablename = p.tbl and policyname = p.pol), ''
  from (values ('employee_work_schedules','ews_read'), ('leave_time_records','ltr_read'),
               ('time_leave_conflicts','tlc_read'), ('time_leave_conflict_entries','tlce_read'),
               ('leave_cancellation_requests','lcr_read')) p(tbl, pol)

  -- ---------- the app can never write these tables directly (functions only)
  union all
  select 'security', 'App cannot write ' || t.name || ' directly',
         to_regclass('public.' || t.name) is not null
         and not has_table_privilege('authenticated', 'public.' || t.name, 'INSERT')
         and not has_table_privilege('authenticated', 'public.' || t.name, 'UPDATE')
         and not has_table_privilege('authenticated', 'public.' || t.name, 'DELETE'), ''
  from (values ('employee_work_schedules'), ('leave_time_records'), ('time_leave_conflicts'),
               ('time_leave_conflict_entries'), ('leave_cancellation_requests')) t(name)

  -- ---------- functions the app is allowed to call
  union all
  select 'functions', 'App can call ' || f.sig,
         to_regprocedure(f.sig) is not null and has_function_privilege('authenticated', f.sig, 'EXECUTE'), ''
  from (values ('public.is_work_day(uuid,date)'),
               ('public.employee_working_minutes(uuid,date)'),
               ('public.employee_working_minutes_between(uuid,date,date)'),
               ('public.employee_leave_minutes(uuid,date)'),
               ('public.employee_available_minutes(uuid,date)'),
               ('public.my_work_schedule(date)'),
               ('public.timesheet_date_open(uuid,date)'),
               ('public.request_leave_cancellation(uuid,text)'),
               ('public.decide_leave_cancellation(uuid,text,text)'),
               ('public.resolve_time_leave_conflict(uuid,text,text)'),
               ('public.leave_sync_report()'),
               ('public.team_leave_clash(date,date,text)'),
               ('public.team_availability(date)'),
               ('public.set_employee_schedule(uuid,date,smallint[],integer,integer,integer,integer,text)'),
               ('public.clear_employee_schedule(uuid)')) f(sig)

  -- ---------- internal helpers must NOT be callable from the app
  union all
  select 'security', 'App cannot call internal ' || f.sig,
         to_regprocedure(f.sig) is not null and not has_function_privilege('authenticated', f.sig, 'EXECUTE'), ''
  from (values ('public.employee_session_minutes(public.work_schedule,text)'),
               ('public._entry_hits_leave(integer,integer,text,public.work_schedule)'),
               ('public._detect_leave_conflicts(uuid)'),
               ('public._leave_days_in_year(date,date,text,numeric,integer)'),
               ('public._assert_leave_balance(uuid,public.leave_type,date,date,text,numeric,uuid)'),
               ('public.sync_leave_time_records(uuid,boolean)'),
               ('public.revoke_leave_time_records(uuid)'),
               ('public.org_settings_before_write()'),
               ('public.get_employee_work_schedule(uuid,date)')) f(sig)

  -- ---------- every SECURITY DEFINER function added by 0006 has a safe search_path
  union all
  select 'security', 'All SECURITY DEFINER functions pin search_path',
         not exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.prosecdef
             and p.proname in ('is_work_day','employee_working_minutes','employee_working_minutes_between',
                 'employee_leave_minutes','employee_available_minutes','my_work_schedule','timesheet_date_open',
                 'request_leave_cancellation','decide_leave_cancellation','resolve_time_leave_conflict',
                 'leave_sync_report','team_leave_clash','team_availability','set_employee_schedule',
                 'clear_employee_schedule','employee_session_minutes','_entry_hits_leave','_detect_leave_conflicts',
                 'sync_leave_time_records','revoke_leave_time_records','get_employee_work_schedule',
                 'org_settings_before_write')
             and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) cfg where cfg like 'search_path=%')), ''

  -- ---------- org_settings validation trigger is installed
  union all
  select 'security', 'Trigger org_settings_validate',
         exists (select 1 from pg_trigger where tgname = 'org_settings_validate' and not tgisinternal), 'validates schedule + backdating'

  -- ---------- schedule invariant holds for the org default
  union all
  select 'data', 'Org working schedule is internally consistent',
         coalesce((select bool_and(day_start_min <= break_start_min and break_start_min <= break_end_min
                     and break_end_min <= day_end_min and day_end_min > day_start_min
                     and timesheet_backdate_days between 0 and 30
                     and array_length(work_days, 1) >= 1)
                   from public.org_settings), false),
         coalesce((select 'backdating = ' || timesheet_backdate_days || ' working day(s)' from public.org_settings limit 1), '')

  -- ---------- every approved leave on a working day has an active absence record (back-fill worked)
  union all
  select 'data', 'Approved leave is reflected in leave_time_records',
         coalesce((xpath('/row/c/text()', query_to_xml(
           $q$select count(*) as c from public.leave_requests l
              where l.status = 'approved'
                and public.working_days(l.start_date, l.end_date) > 0
                and not exists (select 1 from public.leave_time_records r
                                where r.leave_request_id = l.id and r.status = 'active')$q$,
           false, true, '')))[1]::text::bigint = 0, false),
         coalesce((xpath('/row/c/text()', query_to_xml(
           $q$select count(*) as c from public.leave_time_records where status = 'active'$q$, false, true, '')))[1]::text::bigint, 0)::text || ' active records'

  -- ---------- no fake "leave" projects were introduced
  union all
  select 'data', 'No fake leave projects (leave never enters time_entries)',
         not exists (select 1 from public.projects where code ilike '%leave%' or name ilike '%annual leave%'), ''

  -- ---------- no accidental local test data landed in the project
  union all
  select 'data', 'No accidental test data (@co.test / @u06.test / "test" schema)',
         not exists (select 1 from public.profiles where email like '%@co.test' or email like '%@u06.test')
         and not exists (select 1 from pg_namespace where nspname = 'test'), ''

  -- ---------- things for you to act on (info)
  union all
  select 'info', 'Open work/leave conflicts awaiting resolution',
         true,
         coalesce((xpath('/row/c/text()', query_to_xml(
           $q$select count(*) as c from public.time_leave_conflicts where status = 'open'$q$, false, true, '')))[1]::text::bigint, 0)::text
  union all
  select 'info', 'Pending leave-cancellation requests',
         true,
         coalesce((xpath('/row/c/text()', query_to_xml(
           $q$select count(*) as c from public.leave_cancellation_requests where status = 'pending'$q$, false, true, '')))[1]::text::bigint, 0)::text
  union all
  select 'info', 'Historical (estimated) absence records from back-fill',
         true,
         coalesce((xpath('/row/c/text()', query_to_xml(
           $q$select count(*) as c from public.leave_time_records where historical_estimate$q$, false, true, '')))[1]::text::bigint, 0)::text
  union all
  select 'info', 'Employee schedule overrides configured',
         true,
         coalesce((xpath('/row/c/text()', query_to_xml(
           $q$select count(*) as c from public.employee_work_schedules$q$, false, true, '')))[1]::text::bigint, 0)::text
)
select area, check_name, ok, detail
from checks
order by ok, area, check_name;
