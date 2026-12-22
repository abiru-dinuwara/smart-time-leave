-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0012 QA remediation suite, on the POPULATED database after 0012
-- (realistic upgrade 0001 → 0011 → 0012 with approved / pending leave,
-- timesheets, holidays and audit history already present).
-- Fixture clock: org_today() = 2026-11-26 (Thursday).
-- Test names carry the QA workbook IDs (STLA-xxx) and the bug IDs.
-- =====================================================================
do $guard$
begin
  if to_regclass('test.results') is null
     or exists (select 1 from pg_roles where rolname in ('supabase_admin', 'supabase_auth_admin')) then
    raise exception 'Run this test only against the temporary local test database.';
  end if;
end $guard$;

\o /dev/null
truncate test.results;
select test.logout();

-- Actors (from earlier suites): HR test.v('9a'), CHRO test.v('c1'), CEO test.v('f1'),
-- System Administrator test.v('a1'), Project Manager test.w('a7'), Employee test.w('e1').
create or replace function test.audit_since(p_n bigint) returns setof public.audit_logs
language sql stable security definer set search_path = '' as $$
  select * from public.audit_logs where id > p_n order by id
$$;
create or replace function test.last_audit() returns bigint
language sql stable security definer set search_path = '' as $$
  select coalesce(max(id), 0) from public.audit_logs
$$;
grant execute on function test.audit_since(bigint), test.last_audit() to authenticated;
create temp table t12 (k text primary key, v bigint);
grant all on t12 to authenticated;

-- ===================================================================== STRUCTURE
select test.ok('0012 Old 8-argument set_employee_schedule is gone (no unvalidated path left)',
  to_regprocedure('public.set_employee_schedule(uuid,date,smallint[],integer,integer,integer,integer,text)') is null);
select test.ok('0012 New schedule / holiday functions exist',
  to_regprocedure('public.set_employee_schedule(uuid,date,smallint[],integer,integer,integer,integer,text,boolean)') is not null
  and to_regprocedure('public.add_holiday(date,text,text,boolean)') is not null
  and to_regprocedure('public.remove_holiday(uuid,text,boolean)') is not null);
select test.ok('SEC anon cannot execute the new functions',
  not has_function_privilege('anon', 'public.set_employee_schedule(uuid,date,smallint[],integer,integer,integer,integer,text,boolean)', 'execute')
  and not has_function_privilege('anon', 'public.add_holiday(date,text,text,boolean)', 'execute')
  and not has_function_privilege('anon', 'public.remove_holiday(uuid,text,boolean)', 'execute'));
select test.ok('SEC RLS is still enabled on every public table',
  not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
              where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity));
select test.ok('SEC No policy grants unrestricted access (no USING true / WITH CHECK true for authenticated)',
  not exists (select 1 from pg_policies where schemaname = 'public' and (qual = 'true' or with_check = 'true')));
select test.ok('SEC Every SECURITY DEFINER function in public pins search_path',
  not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.prosecdef
                and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%')));
select test.ok('PRESERVE Upgrade path without the five-day file keeps its project read policy',
  (select qual from pg_policies where tablename = 'projects' and policyname = 'projects_read') = 'is_member()');
select test.ok('PRESERVE No data rewritten: leave consumption rows still match approved leave',
  not exists (select 1 from public.leave_requests l where l.status = 'approved'
              and not exists (select 1 from public.leave_consumption c where c.leave_request_id = l.id and c.status = 'active')));

-- ===================================================================== BUG-001 Project creation
select test.login(test.w('a7')); set role authenticated;
select test.noerr('STLA-095 BUG-001 Project Manager creates a project (INSERT … RETURNING, as the app does)',
  $$with x as (insert into public.projects(code, name, pm_id, planned_hours, prior_hours)
       values ('QA12A', 'QA 0012 project', auth.uid(), 0, 0) returning id)
    insert into t12 select 'proj', count(*) from x$$);
select test.ok('STLA-095 The new project is owned by the PM and readable by them',
  (select pm_id = auth.uid() and status = 'active' from public.projects where code = 'QA12A'));
select test.noerr('STLA-096 Optional dates and zero planned hours are accepted (policy preserved)',
  $$insert into public.projects(code, name, pm_id, start_date, deadline, planned_hours, prior_hours)
    values ('QA12B', 'No dates', auth.uid(), null, null, 0, 0) returning id$$);
select test.err('STLA-097 A PM cannot create a project owned by someone else',
  $$insert into public.projects(code, name, pm_id) values ('QA12C', 'Other', test.w('e1')) returning id$$, 'row-level security');
select test.err('STLA-098 Duplicate project code is refused by the database',
  $$insert into public.projects(code, name, pm_id) values ('QA12A', 'Dup', auth.uid()) returning id$$, 'duplicate key');
reset role; select test.login(test.w('e1')); set role authenticated;
select test.err('SEC An Employee cannot create projects',
  $$insert into public.projects(code, name, pm_id) values ('QA12D', 'Emp', auth.uid()) returning id$$, 'row-level security');
reset role; select test.login(test.v('9a')); set role authenticated;
select test.err('SEC HR cannot create projects (Project Manager workflow unchanged)',
  $$insert into public.projects(code, name, pm_id) values ('QA12E', 'HR', auth.uid()) returning id$$, 'row-level security');
reset role; select test.logout();
select test.ok('BUG-001 Project creation is audited', exists (select 1 from public.audit_logs where action = 'Project insert' and detail like 'QA12A%'));

-- ===================================================================== BUG-002 Historical schedule corrections
create temp table t12_snap as
  select 'lc'::text as k, md5(coalesce(string_agg(c.id || ':' || c.days || ':' || c.status, ',' order by c.id), '')) as md5 from public.leave_consumption c
  union all
  select 'lr', md5(coalesce(string_agg(l.id || ':' || l.days || ':' || l.status, ',' order by l.id), '')) from public.leave_requests l;
select test.login(test.v('9a')); set role authenticated;
insert into t12 values ('a0', test.last_audit());
select test.noerr('STLA-093 Future schedule change needs no acknowledgement or reason (unchanged)',
  $$select public.set_employee_schedule(test.w('e1'), date '2026-12-07', '{1,2,3,4}', 540, 720, 780, 1020, '')$$);
select test.err('STLA-093 BUG-002 Past effective date without acknowledgement is refused',
  $$select public.set_employee_schedule(test.w('e1'), date '2026-11-02', '{1,2,3,4}', 540, 720, 780, 1020, 'Payroll audit found a wrong schedule')$$,
  'historical correction.*Nothing was saved');
select test.err('STLA-093 BUG-002 Past date, acknowledged, but no reason is refused',
  $$select public.set_employee_schedule(test.w('e1'), date '2026-11-02', '{1,2,3,4}', 540, 720, 780, 1020, '', true)$$, 'needs a reason');
select test.err('STLA-093 BUG-002 Past date, acknowledged, whitespace-only reason is refused',
  $$select public.set_employee_schedule(test.w('e1'), date '2026-11-02', '{1,2,3,4}', 540, 720, 780, 1020, '        ', true)$$, 'needs a reason');
select test.err('STLA-093 BUG-002 Past date, acknowledged, meaningless short reason is refused',
  $$select public.set_employee_schedule(test.w('e1'), date '2026-11-02', '{1,2,3,4}', 540, 720, 780, 1020, 'fix', true)$$, 'at least 10 characters');
select test.err('STLA-093 Reason over 300 characters is refused, not truncated',
  $$select public.set_employee_schedule(test.w('e1'), date '2026-11-02', '{1,2,3,4}', 540, 720, 780, 1020, repeat('r', 301), true)$$, '300 characters');
reset role; select test.logout();
select test.ok('STLA-093 Nothing was saved by the refused corrections',
  not exists (select 1 from public.employee_work_schedules where user_id = test.w('e1') and effective_from = date '2026-11-02'));
select test.login(test.v('9a')); set role authenticated;
select test.noerr('STLA-093 Past date with acknowledgement and a meaningful reason is saved',
  $$select public.set_employee_schedule(test.w('e1'), date '2026-11-02', '{1,2,3,4}', 540, 720, 780, 1020, '  Contract amended to four days from 2 November  ', true)$$);
reset role; select test.logout();
select test.ok('STLA-093 The reason is stored (trimmed) with the schedule',
  (select note from public.employee_work_schedules where user_id = test.w('e1') and effective_from = date '2026-11-02') = 'Contract amended to four days from 2 November');
select test.ok('STLA-088 Audit: classification, actor, effective date, previous and new values, reason',
  exists (select 1 from test.audit_since((select v from t12 where k = 'a0')) a
          where a.action = 'Employee schedule set (historical correction)'
            and a.actor_id = test.v('9a') and a.actor_name is not null and a.at is not null
            and a.detail like '%effective 2026-11-02%'
            and a.detail like '%before: company default days%'
            and a.detail like '%after: days 1,2,3,4, 09:00–17:00, break 12:00–13:00%'
            and a.detail like '%reason: Contract amended to four days from 2 November%'));
select test.ok('STLA-093 Future change is audited as an ordinary change (not a correction)',
  exists (select 1 from test.audit_since((select v from t12 where k = 'a0')) a
          where a.action = 'Employee schedule set' and a.detail like '%effective 2026-12-07%'));
select test.login(test.v('c1')); set role authenticated;
select test.noerr('STLA-092 CHRO can correct the same date again; the audit shows the earlier override as "before"',
  $$select public.set_employee_schedule(test.w('e1'), date '2026-11-02', '{1,2,3,4,5}', 540, 720, 780, 1020, 'Correction reverted: five-day contract confirmed', true)$$);
reset role; select test.logout();
select test.ok('STLA-092 Second correction audit records the previous override values',
  exists (select 1 from test.audit_since((select v from t12 where k = 'a0')) a
          where a.actor_id = test.v('c1') and a.detail like '%before: override days 1,2,3,4,%' and a.detail like '%after: days 1,2,3,4,5,%'));
select test.ok('POLICY No historical recalculation: approved leave and its consumption are unchanged by the corrections',
  (select md5(coalesce(string_agg(c.id || ':' || c.days || ':' || c.status, ',' order by c.id), '')) from public.leave_consumption c)
    = (select md5 from t12_snap where k = 'lc')
  and (select md5(coalesce(string_agg(l.id || ':' || l.days || ':' || l.status, ',' order by l.id), '')) from public.leave_requests l)
    = (select md5 from t12_snap where k = 'lr'));
select test.login(test.w('e1')); set role authenticated;
select test.err('SEC An Employee cannot change schedules',
  $$select public.set_employee_schedule(auth.uid(), date '2026-12-14', '{1,2,3}', 540, 720, 780, 1020, '')$$, 'Only HR or the CHRO');
reset role; select test.login(test.v('a1')); set role authenticated;
select test.err('SEC The System Administrator cannot change schedules (unchanged)',
  $$select public.set_employee_schedule(test.w('e1'), date '2026-12-14', '{1,2,3}', 540, 720, 780, 1020, '')$$, 'Only HR or the CHRO');
reset role; select test.login(test.v('f1')); set role authenticated;
select test.err('SEC The CEO cannot change schedules (unchanged)',
  $$select public.set_employee_schedule(test.w('e1'), date '2026-12-14', '{1,2,3}', 540, 720, 780, 1020, '')$$, 'Only HR or the CHRO');
reset role; select test.login(test.v('9a')); set role authenticated;
select test.err('PRESERVE Exempt roles still cannot be given a personal schedule',
  $$select public.set_employee_schedule(test.v('f1'), date '2026-12-14', '{1,2,3}', 540, 720, 780, 1020, '')$$, 'no personal timesheet');
select test.err('PRESERVE A schedule already in effect still cannot be deleted',
  $$select public.clear_employee_schedule((select id from public.employee_work_schedules where user_id = test.w('e1') and effective_from = date '2026-11-02'))$$, 'cannot be removed');
select test.noerr('PRESERVE A future override can still be removed',
  $$select public.clear_employee_schedule((select id from public.employee_work_schedules where user_id = test.w('e1') and effective_from = date '2026-12-07'))$$);
select test.ok('PRESERVE Today counts as current, not historical (organisation time zone)',
  (select (public.schedule_change_impact(test.w('e1'), public.org_today()) ->> 'historical')::boolean = false));
reset role; select test.logout();

-- ===================================================================== BUG-002 scope: holidays
select test.login(test.v('9a')); set role authenticated;
insert into t12 values ('a1', test.last_audit());
select test.noerr('PRESERVE Future holiday: direct insert still works (no ack needed)',
  $$insert into public.holidays(holiday_date, name) values (date '2027-01-05', 'QA future holiday')$$);
select test.noerr('PRESERVE Future holiday via add_holiday needs no reason',
  $$select public.add_holiday(date '2027-01-06', 'QA future 2')$$);
select test.err('BUG-002 Past holiday: direct table insert is refused',
  $$insert into public.holidays(holiday_date, name) values (date '2026-11-03', 'QA past')$$, 'historical correction');
select test.err('BUG-002 Past holiday via add_holiday without acknowledgement is refused',
  $$select public.add_holiday(date '2026-11-03', 'QA past', 'Office closed for the flood clean-up', false)$$, 'historical correction.*Nothing was saved');
select test.err('BUG-002 Past holiday, acknowledged, short reason is refused',
  $$select public.add_holiday(date '2026-11-03', 'QA past', 'oops', true)$$, 'at least 10 characters');
select test.noerr('BUG-002 Past holiday with acknowledgement and reason is added',
  $$select public.add_holiday(date '2026-11-03', 'QA past', 'Office closed for the flood clean-up', true)$$);
select test.err('BUG-002 Past holiday: direct table delete is refused',
  $$delete from public.holidays where holiday_date = date '2026-11-03'$$, 'historical correction');
select test.noerr('BUG-002 Past holiday: direct rename attempt runs but changes nothing (no update policy)',
  $$update public.holidays set name = 'Renamed' where holiday_date = date '2026-11-03'$$);
select test.ok('BUG-002 Past holiday name unchanged', (select name from public.holidays where holiday_date = date '2026-11-03') = 'QA past');
select test.err('BUG-002 Past holiday removal without a reason is refused',
  $$select public.remove_holiday((select id from public.holidays where holiday_date = date '2026-11-03'), '', true)$$, 'needs a reason');
select test.noerr('BUG-002 Past holiday removal with acknowledgement and reason succeeds',
  $$select public.remove_holiday((select id from public.holidays where holiday_date = date '2026-11-03'), 'Added by mistake, office was open', true)$$);
select test.noerr('PRESERVE Future holiday removal via remove_holiday needs no reason',
  $$select public.remove_holiday((select id from public.holidays where holiday_date = date '2027-01-06'))$$);
select test.noerr('PRESERVE Future holiday: direct delete still works',
  $$delete from public.holidays where holiday_date = date '2027-01-05'$$);
select test.noerr('PRESERVE Holidays still cannot be edited in place by app users (no update policy)',
  $$update public.holidays set holiday_date = date '2026-11-04' where holiday_date = date '2027-12-24'$$);
select test.ok('PRESERVE The holiday date is unchanged', exists (select 1 from public.holidays where holiday_date = date '2027-12-24'));
reset role; select test.logout();
select test.ok('BUG-002 Holiday corrections are audited with actor and reason',
  (select count(*) from test.audit_since((select v from t12 where k = 'a1')) a
   where a.actor_id = test.v('9a') and a.action in ('Holiday added (historical correction)', 'Holiday removed (historical correction)')
     and a.detail like '%reason:%') = 2);
select test.login(test.w('a7')); set role authenticated;
select test.err('SEC A Project Manager cannot add holidays through the function',
  $$select public.add_holiday(date '2027-02-01', 'PM holiday')$$, 'Only HR or the CHRO');
select test.err('SEC A Project Manager cannot remove holidays through the function',
  $$select public.remove_holiday((select id from public.holidays where holiday_date = date '2027-12-24'))$$, 'Only HR or the CHRO|not found');
reset role; select test.login(test.v('a1')); set role authenticated;
select test.err('SEC The System Administrator cannot add holidays (unchanged)',
  $$select public.add_holiday(date '2027-02-01', 'Admin holiday')$$, 'Only HR or the CHRO');
reset role; select test.logout();

-- ===================================================================== BUG-003 Leave entitlements
select test.login(test.v('9a')); set role authenticated;
insert into t12 values ('a2', test.last_audit());
select test.noerr('STLA-082 BUG-003 HR updates the annual entitlement',
  $$select public.save_leave_policies((select jsonb_agg(jsonb_build_object('type', type, 'days_per_year',
      case when type = 'annual' then 21 else days_per_year end, 'note', coalesce(note, ''))) from public.leave_policies))$$);
reset role; select test.login(test.v('c1')); set role authenticated;
select test.noerr('STLA-084 BUG-003 CHRO updates the casual entitlement and marks unpaid unlimited',
  $$select public.save_leave_policies((select jsonb_agg(jsonb_build_object('type', type, 'days_per_year',
      case when type = 'casual' then 6 when type = 'unpaid' then null else days_per_year end, 'note', coalesce(note, ''))) from public.leave_policies))$$);
reset role; select test.logout();
select test.ok('STLA-082/084 Saved values are in the database',
  (select days_per_year from public.leave_policies where type = 'annual') = 21
  and (select days_per_year from public.leave_policies where type = 'casual') = 6
  and (select days_per_year from public.leave_policies where type = 'unpaid') is null);
select test.ok('STLA-082 Audit shows previous -> new allowance and the actor',
  exists (select 1 from test.audit_since((select v from t12 where k = 'a2')) a
          where a.action = 'Leave policy changed' and a.actor_id = test.v('9a') and a.detail ~ '^annual: [0-9.]+ -> 21.0 days'));
select test.ok('STLA-084 Unchanged leave types are not logged on every save',
  (select count(*) from test.audit_since((select v from t12 where k = 'a2')) a where a.action = 'Leave policy changed') = 2);
select test.login(test.w('a7')); set role authenticated;
select test.err('SEC A Project Manager cannot change entitlements',
  $$select public.save_leave_policies((select jsonb_agg(jsonb_build_object('type', type, 'days_per_year', 99, 'note', '')) from public.leave_policies))$$,
  'Only HR or the CHRO');
reset role; select test.login(test.v('a1')); set role authenticated;
select test.err('SEC The System Administrator cannot change entitlements (unchanged)',
  $$select public.save_leave_policies((select jsonb_agg(jsonb_build_object('type', type, 'days_per_year', 99, 'note', '')) from public.leave_policies))$$,
  'Only HR or the CHRO');
reset role; select test.logout();
select test.ok('POLICY Approved leave consumption snapshots were not recalculated by the policy change',
  (select count(*) from public.leave_consumption where status = 'active' and basis = 'approval_snapshot') > 0);

-- ===================================================================== STLA-066 finalised leave protection (existing behaviour)
select test.login(test.w('e1')); set role authenticated;
select test.noerr('STLA-066 Approved leave cannot be edited by the requester (refused or no rows changed)',
  $$do $d$ declare n int; begin
      begin
        update public.leave_requests set reason = 'changed after approval' where user_id = auth.uid() and status = 'approved';
        get diagnostics n = row_count;
      exception when others then n := 0;
      end;
      if n <> 0 then raise exception 'approved leave was edited (% rows)', n; end if;
    end $d$ $$);
reset role; select test.logout();

-- ===================================================================== Blocked QA cases, with fixtures (Phase 3.5)
-- STLA-014 / 015 permission isolation
select test.login(test.w('e1')); set role authenticated;
select test.ok('STLA-014 An Employee cannot read another employee''s leave', not exists (select 1 from public.leave_requests where user_id = test.v('e1')));
select test.ok('STLA-014 An Employee cannot read another employee''s timesheets', not exists (select 1 from public.daily_timesheets where user_id = test.v('e1')));
select test.ok('STLA-014 An Employee still reads their own leave', exists (select 1 from public.leave_requests where user_id = auth.uid()));
select test.noerr('STLA-014 Manipulated id: updating someone else''s leave runs but changes nothing',
  $$update public.leave_requests set reason = 'tampered' where user_id = test.v('e1')$$);
reset role; select test.login(test.w('b7')); set role authenticated;
select test.ok('STLA-015 A Manager cannot read leave of another Manager''s employee', not exists (select 1 from public.leave_requests where user_id = test.v('e1')));
select test.ok('STLA-015 A Manager reads leave of their own reports', exists (select 1 from public.leave_requests where user_id = test.w('e1')));
reset role; select test.login(test.w('a7')); set role authenticated;
select test.noerr('STLA-015 Cross-PM update attempt changes nothing',
  $$update public.projects set status = 'archived' where id = '10000000-0000-0000-0000-0000000001f1'$$);
reset role; select test.logout();
select test.ok('STLA-014 The other employee''s leave was not tampered with', not exists (select 1 from public.leave_requests where reason = 'tampered'));
select test.ok('STLA-015 The other PM''s project is still active', (select status from public.projects where id = '10000000-0000-0000-0000-0000000001f1') = 'active');

-- STLA-061 overlapping team leave: no staffing threshold, no automatic rejection (policy 5.4)
select test.login(test.w('e2')); set role authenticated;
select test.noerr('STLA-061 Two people in the same team can request the same dates (no automatic threshold)',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status) values (auth.uid(), 'annual', date '2027-03-01', date '2027-03-01', 'Team overlap check A', 'pending')$$);
reset role; select test.login(test.w('e1')); set role authenticated;
select test.noerr('STLA-061 Overlapping request by a teammate is accepted for the approver to decide',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status) values (auth.uid(), 'annual', date '2027-03-01', date '2027-03-01', 'Team overlap check B', 'pending')$$);
reset role; select test.logout();
select test.ok('STLA-061 Both stay pending (nothing auto-approved or auto-rejected)',
  (select count(*) from public.leave_requests where start_date = date '2027-03-01' and user_id in (test.w('e1'), test.w('e2')) and status = 'pending') = 2);

-- STLA-087 schedule settings access (company default = System Administrator; personal schedules = HR / CHRO)
select test.login(test.v('9a')); set role authenticated;
select test.noerr('STLA-087 HR update of the company default schedule runs but changes nothing', $$update public.org_settings set work_days = '{1,2,3}' where id$$);
reset role; select test.logout();
select test.ok('STLA-087 Company working days unchanged by HR', (select work_days <> '{1,2,3}' from public.org_settings));
select test.login(test.v('a1')); set role authenticated;
select test.noerr('STLA-087 Admin saves the back-dating window (same value, audited path)',
  $$update public.org_settings set timesheet_backdate_days = timesheet_backdate_days where id$$);
reset role; select test.logout();

-- STLA-105 / 106 administrative permissions
select test.login(test.v('9a')); set role authenticated;
select test.ok('STLA-105 HR cannot change roles (no rows updated / refused)',
  (select role from public.profiles where id = test.w('e5')) = 'employee');
select test.err('STLA-105 HR role change attempt is refused or ignored',
  $$do $d$ begin
      update public.profiles set role = 'manager' where id = test.w('e5');
      if (select role from public.profiles where id = test.w('e5')) = 'manager' then raise exception 'role changed'; end if;
      raise exception 'not changed';
    end $d$ $$, 'not changed|not allowed|managed by|permission|row-level');
reset role; select test.login(test.w('e1')); set role authenticated;
select test.err('STLA-106 An Employee cannot change their own role',
  $$update public.profiles set role = 'hr' where id = auth.uid()$$, 'only change your name|managed by');
select test.err('STLA-106 An Employee cannot remove their own approver',
  $$update public.profiles set manager_id = null where id = auth.uid()$$, 'only change your name|managed by');
reset role; select test.logout();

-- STLA-113 / 114 administrator protection and approver reassignment
select test.login(test.v('a1')); set role authenticated;
select test.noerr('STLA-114 The System Administrator reassigns an approver (e5: b7 -> Manager b1)',
  $$update public.profiles set manager_id = test.v('b1') where id = test.w('e5')$$);
reset role; select test.logout();
select test.ok('STLA-114 Reassignment saved and audited with old -> new approver',
  (select manager_id from public.profiles where id = test.w('e5')) = test.v('b1')
  and exists (select 1 from public.audit_logs where action = 'Reporting approver changed' and detail like 'Sam Same%' and actor_id = test.v('a1')));
select test.login(test.v('a1')); set role authenticated;
select test.err('STLA-114 An approver with the wrong role is refused', $$update public.profiles set manager_id = test.v('9a') where id = test.w('e5')$$, 'approver|must');
select test.err('STLA-113 An administrator cannot deactivate their own account (or the last active admin)',
  $$update public.profiles set active = false where id = auth.uid()$$, 'only change your name|At least one active System Administrator');
reset role; select test.logout();

-- STLA-112 activation without an approver (policy POL-02 preserved)
select test.ok('STLA-112 An active account without an approver exists and stays active', (select active and manager_id is null from public.profiles where id = '00000000-0000-0000-0000-0000000000e3'));
select test.login('00000000-0000-0000-0000-0000000000e3'); set role authenticated;
select test.ok('STLA-112 The account can sign in and read its own profile', exists (select 1 from public.profiles where id = auth.uid()));
select test.err('STLA-112 Submitting leave is blocked with an explanation until an approver is assigned',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status) values (auth.uid(), 'annual', date '2027-03-08', date '2027-03-08', 'No approver yet', 'pending')$$,
  'do not have an assigned');
reset role; select test.logout();

-- STLA-122 database QA preflight (operator-only, read-only)
select test.ok('STLA-122 qa_0011_preflight is not callable by app users', not has_function_privilege('authenticated', 'public.qa_0011_preflight()', 'execute'));
select test.noerr('STLA-122 The operator can run the preflight after 0012', $$select count(*) from public.qa_0011_preflight()$$);

\o
\echo ===== UPDATE 0012 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more UPDATE 0012 tests failed.';
  end if;
end $$;
