-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0011 QA / validation / business-logic suite.
-- Runs against the populated database AFTER 0011 (realistic upgrade from 0010;
-- fixture clock: org_today() = 2026-11-26, a Thursday).
-- Test names carry the QA register IDs (docs/UPDATE-0011-QA-REGISTER.md).
-- =====================================================================
do $guard$
begin
  if to_regclass('test.results') is null
     or exists (select 1 from pg_roles where rolname in ('supabase_admin', 'supabase_auth_admin')) then
    raise exception 'Run this test only against the temporary local test database.';
  end if;
end $guard$;

-- Fixture IDs: 11000000-0000-0000-0000-0000000000<xx>
--   b7 Manager -> CHRO c1 (from 0010 suite)    a7 Project Manager -> b7
--   e1 Employee -> b7   e2 "Sam Same" -> b7   e5 "Sam Same" -> b7   e3 Employee (Tue–Sat schedule) -> b7
create or replace function test.w(p text) returns uuid language sql immutable as $$
  select ('11000000-0000-0000-0000-0000000000' || p)::uuid
$$;
create or replace function test.d11(k int) returns date language sql immutable as $$
  select date '2027-06-07' + 7 * k     -- Mondays
$$;
create or replace function test.rev(p_leave uuid) returns int
language sql stable security definer set search_path = '' as $$
  select revision from public.leave_requests where id = p_leave
$$;
create or replace function test.tsrev(p_user uuid, p_date date) returns int
language sql stable security definer set search_path = '' as $$
  select revision from public.daily_timesheets where user_id = p_user and work_date = p_date
$$;
create or replace function test.req11(p_type text, p_start date, p_end date, p_half text default 'none') returns void language sql as $$
  insert into public.leave_requests(user_id, type, start_date, end_date, half, reason, status)
  values (auth.uid(), p_type::public.leave_type, p_start, p_end, p_half, 'QA reason ' || p_start, 'pending')
$$;
create or replace function test.log11(p_start time, p_end time) returns void language sql as $$
  insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min)
  values (auth.uid(), public.org_today(), '10000000-0000-0000-0000-0000000001f1', 'QA task', 'QA work', p_start, p_end, 0)
$$;
create or replace function test.entry11(p_user uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select id from public.time_entries where user_id = p_user and work_date = public.org_today() order by created_at limit 1
$$;
create or replace function test.conflict11(p_user uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select id from public.time_leave_conflicts where user_id = p_user and work_date = public.org_today() order by created_at desc limit 1
$$;
create or replace function test.cons(p_leave uuid) returns text
language sql stable security definer set search_path = '' as $$
  select string_agg(year || ':' || days || ':' || basis || ':' || status, ',' order by year) from public.leave_consumption where leave_request_id = p_leave
$$;
grant execute on all functions in schema test to authenticated;

\o /dev/null
truncate test.results;
reset role; select test.logout();

-- ===================================================================== UPGRADE / SCHEMA
select test.ok('DB-UPG 0011 added server-generated revisions to leave and timesheets',
  (select count(*) from information_schema.columns where table_schema = 'public' and column_name = 'revision'
     and table_name in ('leave_requests', 'daily_timesheets')) = 2);
select test.ok('BUG-LV-03 Every approved legacy request was back-filled into leave_consumption',
  not exists (select 1 from public.leave_requests l where l.status = 'approved'
              and not exists (select 1 from public.leave_consumption c where c.leave_request_id = l.id)));
select test.ok('BUG-LV-03 Back-fill used the approved day totals (single-year sums match)',
  not exists (select 1 from public.leave_requests l join public.leave_consumption c on c.leave_request_id = l.id
              where l.status = 'approved' and c.basis = 'legacy_single_year' and c.days <> l.days));
select test.ok('BUG-LV-03 Cross-year legacy back-fill sums to the approved total or is flagged uncertain',
  not exists (select 1 from public.leave_requests l
              where l.status = 'approved' and extract(year from l.start_date) <> extract(year from l.end_date)
                and (select sum(days) from public.leave_consumption c where c.leave_request_id = l.id) <> l.days
                and not exists (select 1 from public.leave_consumption c where c.leave_request_id = l.id and c.basis = 'legacy_split_uncertain')));
select test.ok('APR-01 The optional-check decide_leave signature was removed',
  to_regprocedure('public.decide_leave(uuid,text,text,jsonb)') is null
  and to_regprocedure('public.decide_leave(uuid,text,text,integer)') is not null);
select test.ok('BUG-TS-02 The revision-less decide_timesheet_day signature was removed',
  to_regprocedure('public.decide_timesheet_day(uuid,date,text,text)') is null
  and to_regprocedure('public.decide_timesheet_day(uuid,date,text,text,integer)') is not null);
select test.ok('SEC-05 Staged CHECK constraints are in place (data was clean)',
  (select count(*) from pg_constraint where conname in (
     'time_entries_task_len_chk', 'time_entries_description_len_chk', 'time_entries_break_max_chk',
     'leave_requests_reason_len_chk', 'leave_requests_note_len_chk', 'lcr_reason_len_chk', 'lcr_note_len_chk',
     'daily_timesheets_note_len_chk', 'tlc_note_len_chk', 'projects_name_chk', 'projects_description_len_chk',
     'projects_dates_chk', 'org_settings_name_chk', 'holidays_name_chk', 'leave_policies_note_len_chk', 'ews_note_len_chk')) = 16);
select test.ok('ADM-03 Case-insensitive unique email index exists', to_regclass('public.profiles_email_lower_key') is not null);
select test.ok('PRESERVE Eight roles + retired Leadership in the enum',
  (select count(*) from unnest(enum_range(null::public.app_role))) = 9);
select test.ok('PRESERVE No delete policy on leave requests', not exists (select 1 from pg_policies where tablename = 'leave_requests' and cmd = 'DELETE'));
select test.ok('PRESERVE The primary System Administrator is unchanged',
  (select role = 'admin' and active and not tracks_time and manager_id is null from public.profiles where lower(email) = 'admin@gmail.com'));

-- ===================================================================== SETUP (trusted operator)
insert into auth.users(id, email, raw_user_meta_data) values
 (test.w('b7'), 'mgr11@u10.test',  '{"full_name":"Mona Mgr11"}'),
 (test.w('a7'), 'pm11@u10.test',   '{"full_name":"Paz PM11"}'),
 (test.w('e1'), 'emp11@u10.test',  '{"full_name":"Ema Emp11"}'),
 (test.w('e2'), 'same1@u10.test',  '{"full_name":"Sam Same"}'),
 (test.w('e5'), 'same2@u10.test',  '{"full_name":"Sam Same"}'),
 (test.w('e3'), 'emp311@u10.test', '{"full_name":"Tess TueSat11"}');
select test.noerr('Setup: hierarchy for the 0011 fixture',
  $$select public.operator_set_role(test.w('b7'), 'manager', test.v('c1')),
           public.operator_set_role(test.w('a7'), 'pm', test.w('b7')),
           public.operator_set_role(test.w('e1'), 'employee', test.w('b7')),
           public.operator_set_role(test.w('e2'), 'employee', test.w('b7')),
           public.operator_set_role(test.w('e5'), 'employee', test.w('b7')),
           public.operator_set_role(test.w('e3'), 'employee', test.w('b7'))$$);
insert into public.project_members(project_id, employee_id)
select '10000000-0000-0000-0000-0000000001f1', unnest(array[test.w('e1'), test.w('e2'), test.w('a7'), test.w('e3')]);
insert into public.projects(id, code, name, pm_id, planned_hours)
values ('11000000-0000-0000-0000-0000000001f2', 'PRJ11', 'Project 11', test.w('a7'), 50);
update public.leave_policies set days_per_year = 20 where type = 'annual';
update public.leave_policies set days_per_year = 5 where type = 'casual';

-- ===================================================================== TEXT AND RANGE RULES (no truncation)
select test.login(test.w('e1')); set role authenticated;
select test.err('BUG-TS-06 Task over 200 characters is refused, not truncated',
  $$insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min)
    values (auth.uid(), public.org_today(), '10000000-0000-0000-0000-0000000001f1', repeat('t', 201), 'x', '09:00', '10:00', 0)$$, '200 characters');
select test.err('BUG-TS-06 Description over 1,000 characters is refused',
  $$insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min)
    values (auth.uid(), public.org_today(), '10000000-0000-0000-0000-0000000001f1', 'T', repeat('d', 1001), '09:00', '10:00', 0)$$, '1000 characters');
select test.err('BUG-TS-06 Break over 600 minutes is refused',
  $$insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min)
    values (auth.uid(), public.org_today(), '10000000-0000-0000-0000-0000000001f1', 'T', 'D', '06:00', '20:00', 601)$$, '600 minutes');
select test.ok('BUG-TS-06 Nothing was saved by the refused entries', (select count(*) from public.time_entries where user_id = auth.uid()) = 0);
select test.err('BUG-LV-06 Leave reason over 1,000 characters is refused',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status)
    values (auth.uid(), 'annual', test.d11(30), test.d11(30), repeat('r', 1001), 'pending')$$, '1000 characters');
select test.noerr('BUG-LV-06 A 1,000-character reason is accepted exactly',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status)
    values (auth.uid(), 'annual', test.d11(30), test.d11(30), repeat('r', 1000), 'draft')$$);
select test.ok('BUG-LV-06 The stored reason is complete (no silent truncation)',
  (select char_length(reason) from public.leave_requests where user_id = auth.uid() and start_date = test.d11(30)) = 1000);

-- ===================================================================== SCHEDULE-AWARE LEAVE (BUG-LV-01/02/07)
reset role; select test.login(test.v('9a')); set role authenticated;
select test.noerr('Setup: HR gives e3 a Tuesday–Saturday schedule from 2027',
  $$select public.set_employee_schedule(test.w('e3'), '2027-01-01', '{2,3,4,5,6}', 540, 780, 840, 1080, 'Tue–Sat')$$);
select test.noerr('Setup: HR gives e2 a schedule with an empty morning session from 2027',
  $$select public.set_employee_schedule(test.w('e2'), '2027-01-01', '{1,2,3,4,5}', 540, 540, 600, 1020, 'Afternoons only')$$);
select test.noerr('Setup: HR adds a company holiday', $$insert into public.holidays(holiday_date, name) values (test.d11(3) + 2, 'QA Holiday')$$);

reset role; select test.login(test.w('e3')); set role authenticated;
select test.noerr('BUG-LV-01 A Saturday is a working day on a Tue–Sat schedule', $$select test.req11('annual', test.d11(0) + 5, test.d11(0) + 5)$$);
select test.ok('BUG-LV-01 The Saturday counts as 1 day', (select days from public.leave_requests where user_id = auth.uid() and start_date = test.d11(0) + 5) = 1);
select test.err('BUG-LV-01 A Monday is a non-working day on a Tue–Sat schedule', $$select test.req11('annual', test.d11(1), test.d11(1))$$, 'no working days in your working schedule');
select test.noerr('BUG-LV-01 A full Monday–Sunday week', $$select test.req11('annual', test.d11(2), test.d11(2) + 6)$$);
select test.ok('BUG-LV-01 …counts the employee''s 5 scheduled days (Tue–Sat)', (select days from public.leave_requests where user_id = auth.uid() and start_date = test.d11(2)) = 5);

reset role; select test.login(test.w('e1')); set role authenticated;
select test.noerr('BUG-LV-02 Leave across a company holiday', $$select test.req11('annual', test.d11(3), test.d11(3) + 4)$$);
select test.ok('BUG-LV-02 …excludes the holiday (4 days, not 5)', (select days from public.leave_requests where user_id = auth.uid() and start_date = test.d11(3)) = 4);

reset role; select test.login(test.w('e2')); set role authenticated;
select test.err('BUG-LV-07 A half day on a session with 0 scheduled minutes is refused',
  $$select test.req11('casual', test.d11(4), test.d11(4), 'AM')$$, 'no scheduled working time');
select test.noerr('BUG-LV-07 The afternoon session (with scheduled time) is allowed', $$select test.req11('casual', test.d11(4), test.d11(4), 'PM')$$);
select test.ok('BUG-LV-07 …as 0.5 day', (select days from public.leave_requests where user_id = auth.uid() and start_date = test.d11(4)) = 0.5);

-- ===================================================================== SNAPSHOTS (BUG-LV-03)
reset role; select test.login(test.w('b7')); set role authenticated;
select test.noerr('BUG-LV-03 Manager approves e1''s 4-day leave with the reviewed revision',
  $$select public.decide_leave(test.lv10(test.w('e1'), test.d11(3)), 'approved', '', test.rev(test.lv10(test.w('e1'), test.d11(3))))$$);
reset role;
select test.ok('BUG-LV-03 Approval created a 4-day snapshot', test.cons(test.lv10(test.w('e1'), test.d11(3))) = '2027:4.0:approval_snapshot:active');
select test.login(test.v('9a')); set role authenticated;
select test.noerr('BUG-LV-03 HR removes the holiday afterwards', $$delete from public.holidays where holiday_date = test.d11(3) + 2$$);
reset role; select test.login(test.w('e1')); set role authenticated;
select test.ok('BUG-LV-03 The approved consumption is unchanged by the later holiday change',
  (select used from public.leave_balance(auth.uid(), 2027) where type = 'annual') = 4);
reset role; select test.login(test.v('9a')); set role authenticated;
select test.ok('BUG-ST-04 The drift is reported for reconciliation (recorded 4, now 5)',
  exists (select 1 from public.leave_schedule_drift() where leave_request_id = test.lv10(test.w('e1'), test.d11(3)) and recorded_days = 4 and current_days = 5));
reset role; select test.login(test.w('e1')); set role authenticated;
select test.noerr('BUG-LV-03 Requester asks to cancel the approved leave',
  $$select public.request_leave_cancellation(test.lv10(test.w('e1'), test.d11(3)), 'Plans changed')$$);
reset role; select test.login(test.w('b7')); set role authenticated;
select test.noerr('BUG-LV-03 Manager approves the cancellation',
  $$select public.decide_leave_cancellation((select id from public.leave_cancellation_requests where leave_request_id = test.lv10(test.w('e1'), test.d11(3))), 'approved', '')$$);
reset role;
select test.ok('BUG-LV-03 The snapshot was released, not deleted', test.cons(test.lv10(test.w('e1'), test.d11(3))) = '2027:4.0:approval_snapshot:released');
select test.err('BUG-LV-03 Snapshots cannot be edited directly (even by the owner role)',
  $$update public.leave_consumption set days = 1 where leave_request_id = test.lv10(test.w('e1'), test.d11(3))$$, 'cannot be edited');
select test.err('BUG-LV-03 Snapshots cannot be deleted', $$delete from public.leave_consumption where leave_request_id = test.lv10(test.w('e1'), test.d11(3))$$, 'permanent');
select test.login(test.w('e1')); set role authenticated;
select test.err('SEC-01 App users cannot write snapshots',
  $$insert into public.leave_consumption(leave_request_id, user_id, leave_type, year, days, basis) values (gen_random_uuid(), auth.uid(), 'annual', 2027, 1, 'approval_snapshot')$$, 'permission denied');
select test.ok('BUG-LV-03 Balance returns to 0 used after the cancellation', (select used from public.leave_balance(auth.uid(), 2027) where type = 'annual') = 0);

-- ===================================================================== REVISIONS + RE-VALIDATION (APR-01/02/05/06)
select test.noerr('APR-01 Setup: e1 submits casual leave', $$select test.req11('casual', test.d11(6), test.d11(6))$$);
select test.ok('APR-01 A new request starts at revision 1', test.rev(test.lv10(test.w('e1'), test.d11(6))) = 1);
select test.noerr('APR-02 The requester edits the reason within 30 minutes',
  $$update public.leave_requests set reason = 'Updated reason' where id = test.lv10(test.w('e1'), test.d11(6))$$);
select test.ok('APR-02 The content change incremented the revision', test.rev(test.lv10(test.w('e1'), test.d11(6))) = 2);
reset role; select test.login(test.w('b7')); set role authenticated;
select test.err('APR-01 A decision without the reviewed revision is refused',
  $$select public.decide_leave(test.lv10(test.w('e1'), test.d11(6)), 'approved', '', null)$$, 'reviewed version');
select test.err('APR-02 A decision on a stale revision is refused',
  $$select public.decide_leave(test.lv10(test.w('e1'), test.d11(6)), 'approved', '', 1)$$, 'edited by the requester');
select test.err('APR-04 An over-long decision note is refused, not truncated',
  $$select public.decide_leave(test.lv10(test.w('e1'), test.d11(6)), 'changes', repeat('n', 501), 2)$$, '500 characters');
select test.noerr('APR-01 The decision on the current revision succeeds',
  $$select public.decide_leave(test.lv10(test.w('e1'), test.d11(6)), 'approved', '', 2)$$);
select test.ok('APR-01 A decision does not change the content revision', test.rev(test.lv10(test.w('e1'), test.d11(6))) = 2);
reset role; select test.login(test.v('b2')); set role authenticated;
select test.err('APR-03 A different team''s Manager cannot decide', $$select public.decide_leave(test.lv10(test.w('e2'), test.d11(4)), 'approved', '', test.rev(test.lv10(test.w('e2'), test.d11(4))))$$, 'assigned|not allowed|only');
reset role; select test.login(test.w('e1')); set role authenticated;
select test.noerr('APR-06 Setup: e1 submits a 5-day annual leave', $$select test.req11('annual', test.d11(5), test.d11(5) + 4)$$);
reset role; select test.login(test.v('9a')); set role authenticated;
select test.noerr('APR-06 Setup: HR adds a holiday inside it afterwards', $$insert into public.holidays(holiday_date, name) values (test.d11(5) + 1, 'Late holiday')$$);
reset role; select test.login(test.w('b7')); set role authenticated;
select test.err('APR-06 Approval is refused while the working days no longer match',
  $$select public.decide_leave(test.lv10(test.w('e1'), test.d11(5)), 'approved', '', test.rev(test.lv10(test.w('e1'), test.d11(5))))$$, 'working days for this request changed');
select test.noerr('APR-06 The approver requests changes instead',
  $$select public.decide_leave(test.lv10(test.w('e1'), test.d11(5)), 'changes', 'Please review: a holiday was added', test.rev(test.lv10(test.w('e1'), test.d11(5))))$$);
reset role; select test.login(test.w('e1')); set role authenticated;
select test.noerr('APR-06 The requester resubmits', $$update public.leave_requests set status = 'pending' where id = test.lv10(test.w('e1'), test.d11(5))$$);
select test.ok('APR-06 Resubmission recalculated the days (4) and bumped the revision',
  (select days = 4 and revision = 2 from test.lrow(test.lv10(test.w('e1'), test.d11(5)))));
reset role; select test.login(test.w('b7')); set role authenticated;
select test.noerr('APR-06 Approval now succeeds',
  $$select public.decide_leave(test.lv10(test.w('e1'), test.d11(5)), 'approved', '', 2)$$);

-- ===================================================================== BALANCE + PREVIEW (BUG-LV-04/05)
reset role; select test.login(test.w('e1')); set role authenticated;
select test.noerr('BUG-LV-05 4 more casual days fit the 5-day allowance', $$select test.req11('casual', test.d11(7), test.d11(7) + 3)$$);
select test.err('BUG-LV-05 A sixth casual day in 2027 is refused', $$select test.req11('casual', test.d11(8), test.d11(8))$$, 'Not enough casual leave in 2027');
select test.ok('BUG-LV-05 The preview shows the shortfall before submitting',
  (public.leave_request_preview('casual', test.d11(8), test.d11(8), 'none', null) -> 'years' -> 0 ->> 'remaining_after')::numeric = -1);
select test.ok('BUG-LV-05 A cross-year preview shows each calendar year separately',
  jsonb_array_length(public.leave_request_preview('annual', date '2027-12-27', date '2028-01-07', 'none', null) -> 'years') = 2);
select test.ok('UX-06 The preview lists non-working days in the range',
  jsonb_array_length(public.leave_request_preview('annual', test.d11(10), test.d11(10) + 6, 'none', null) -> 'non_working') = 2);
select test.ok('SEC-02 The preview cannot exclude someone else''s request (no balance probing)',
  (public.leave_request_preview('casual', test.d11(8), test.d11(8), 'none', test.lv10(test.w('e2'), test.d11(4))) -> 'years' -> 0 ->> 'remaining_after')::numeric = -1);

-- ===================================================================== TEAM CLASH (BUG-LV-08)
reset role; select test.login(test.w('e5')); set role authenticated;
select test.noerr('Setup: the second "Sam Same" requests the clash date', $$select test.req11('annual', test.d11(9), test.d11(9))$$);
reset role; select test.login(test.w('e2')); set role authenticated;
select test.noerr('Setup: the first "Sam Same" requests the same date', $$select test.req11('annual', test.d11(9), test.d11(9))$$);
reset role; select test.login(test.w('e1')); set role authenticated;
select test.ok('BUG-LV-08 Two colleagues with the same name count as two people',
  (public.team_leave_clash(test.d11(9), test.d11(9)) ->> 'affected')::int = 2
  and (public.team_leave_clash(test.d11(9), test.d11(9)) ->> 'pending_people')::int = 2);

-- ===================================================================== AVAILABILITY (BUG-DB-04)
reset role; select test.login(test.w('e3')); set role authenticated;
select test.noerr('Setup: e3 takes a morning half day', $$select test.req11('casual', test.d11(10) + 1, test.d11(10) + 1, 'AM')$$);
select test.noerr('Setup: e3 takes the afternoon of the same day', $$select test.req11('casual', test.d11(10) + 1, test.d11(10) + 1, 'PM')$$);
reset role; select test.login(test.w('b7')); set role authenticated;
select test.noerr('Setup: Manager approves both halves',
  $$select public.decide_leave(l.id, 'approved', '', l.revision) from public.leave_requests l
    where l.user_id = test.w('e3') and l.start_date = test.d11(10) + 1$$);
select test.ok('BUG-DB-04 AM + PM leave on one day counts as a full day away',
  (select full_leave from public.team_availability(test.d11(10) + 1) where user_id = test.w('e3')));
reset role; select test.login(test.v('9a')); set role authenticated;
select test.ok('BUG-DB-06 The organisation overview separates full and partial absence and the workforce',
  public.org_overview(public.org_today(), public.org_today()) ?& array['workforce', 'away_today', 'partial_today']);

-- ===================================================================== TIMESHEETS (BUG-TS-02/03/04/05)
reset role; select test.login(test.w('e1')); set role authenticated;
select test.noerr('BUG-TS-03 Setup: e1 logs 09:00–12:00 today', $$select test.log11('09:00', '12:00')$$);
select test.noerr('BUG-TS-03 Setup: e1 requests a morning half day today', $$select test.req11('annual', public.org_today(), public.org_today(), 'AM')$$);
reset role; select test.login(test.w('b7')); set role authenticated;
select test.noerr('BUG-TS-03 Setup: Manager approves the leave (work already logged)',
  $$select public.decide_leave(test.lv10(test.w('e1'), public.org_today()), 'approved', '', test.rev(test.lv10(test.w('e1'), public.org_today())))$$);
reset role;
select test.ok('BUG-TS-03 The overlap was detected as an open conflict',
  (select status from public.time_leave_conflicts where id = test.conflict11(test.w('e1'))) = 'open');
select test.login(test.w('e1')); set role authenticated;
select test.noerr('BUG-TS-03 e1 submits the timesheet', $$select public.submit_timesheet_day(public.org_today())$$);
reset role; select test.login(test.w('b7')); set role authenticated;
select test.err('BUG-TS-03 The timesheet cannot be approved while work overlaps approved leave',
  $$select public.decide_timesheet_day(test.w('e1'), public.org_today(), 'approved', '', test.tsrev(test.w('e1'), public.org_today()))$$, 'overlaps approved leave');
select test.err('BUG-TS-04 The conflict cannot be marked corrected while the overlap remains',
  $$select public.resolve_time_leave_conflict(test.conflict11(test.w('e1')), 'timesheet_corrected', 'Fixed')$$, 'still overlaps');
select test.err('BUG-TS-02 A timesheet decision needs the reviewed revision',
  $$select public.decide_timesheet_day(test.w('e1'), public.org_today(), 'changes', 'Fix the morning', null)$$, 'reviewed version');
select test.noerr('BUG-TS-03 The approver requests changes',
  $$select public.decide_timesheet_day(test.w('e1'), public.org_today(), 'changes', 'Your morning was leave', test.tsrev(test.w('e1'), public.org_today()))$$);
reset role; select test.login(test.w('e1')); set role authenticated;
select test.noerr('BUG-TS-04 e1 moves the work to the afternoon',
  $$update public.time_entries set start_time = '14:00', end_time = '16:00' where id = test.entry11(test.w('e1'))$$);
reset role; select test.login(test.w('b7')); set role authenticated;
select test.noerr('BUG-TS-04 Now "corrected" is true and accepted',
  $$select public.resolve_time_leave_conflict(test.conflict11(test.w('e1')), 'timesheet_corrected', 'Moved to the afternoon')$$);
reset role; select test.login(test.w('e1')); set role authenticated;
select test.noerr('BUG-TS-02 e1 resubmits', $$select public.submit_timesheet_day(public.org_today())$$);
create temp table seen_rev as select test.tsrev(test.w('e1'), public.org_today()) as r;
grant select on seen_rev to authenticated;
select test.noerr('BUG-TS-02 e1 edits within the 30-minute window', $$update public.time_entries set task = 'QA task (edited)' where id = test.entry11(test.w('e1'))$$);
select test.ok('BUG-TS-02 The entry edit incremented the timesheet revision', test.tsrev(test.w('e1'), public.org_today()) = (select r from seen_rev) + 1);
reset role; select test.login(test.w('b7')); set role authenticated;
select test.err('BUG-TS-02 Approval of the version opened before the edit is refused',
  $$select public.decide_timesheet_day(test.w('e1'), public.org_today(), 'approved', '', (select r from seen_rev))$$, 'changed by the employee');
select test.noerr('BUG-TS-02 Approval of the current version succeeds',
  $$select public.decide_timesheet_day(test.w('e1'), public.org_today(), 'approved', '', test.tsrev(test.w('e1'), public.org_today()))$$);

-- the explicit, audited exception path
reset role; select test.login(test.w('a7')); set role authenticated;
select test.noerr('BUG-TS-04 Setup: PM logs a morning and takes it as leave', $$select test.log11('09:00', '11:00'), test.req11('annual', public.org_today(), public.org_today(), 'AM')$$);
reset role; select test.login(test.w('b7')); set role authenticated;
select test.noerr('Setup: approve', $$select public.decide_leave(test.lv10(test.w('a7'), public.org_today()), 'approved', '', test.rev(test.lv10(test.w('a7'), public.org_today())))$$);
reset role; select test.login(test.w('a7')); set role authenticated;
select test.noerr('Setup: submit', $$select public.submit_timesheet_day(public.org_today())$$);
reset role; select test.login(test.w('b7')); set role authenticated;
select test.err('BUG-TS-04 "Accept as-is" still needs a note', $$select public.resolve_time_leave_conflict(test.conflict11(test.w('a7')), 'accepted', '  ')$$, 'add a note');
select test.noerr('BUG-TS-04 The approver records an explicit exception', $$select public.resolve_time_leave_conflict(test.conflict11(test.w('a7')), 'accepted', 'Worked on the release; leave kept')$$);
select test.noerr('BUG-TS-03 With the exception recorded the timesheet can be approved',
  $$select public.decide_timesheet_day(test.w('a7'), public.org_today(), 'approved', '', test.tsrev(test.w('a7'), public.org_today()))$$);
reset role;
select test.ok('BUG-TS-04 The exception is audited', test.audit10('Conflict accepted as exception', '%Paz PM11%') = 1);

-- tracks_time (BUG-TS-05)
select test.login(test.w('e2')); set role authenticated;
select test.noerr('BUG-TS-05 Setup: e2 logs a draft entry', $$select test.log11('09:00', '10:00')$$);
reset role; select test.login(test.v('a1')); set role authenticated;
select test.noerr('BUG-TS-05 Setup: the System Administrator turns time tracking off for e2',
  $$update public.profiles set tracks_time = false where id = test.w('e2')$$);
reset role; select test.login(test.w('e2')); set role authenticated;
select test.err('BUG-TS-05 Insert refused without time tracking', $$select test.log11('10:00', '11:00')$$, 'Time tracking is not switched on');
select test.ok('BUG-TS-05 Update refused without time tracking (0 rows)', test.rows($$update public.time_entries set task = 'x' where id = test.entry11(test.w('e2'))$$) = 0);
select test.ok('BUG-TS-05 Delete refused without time tracking (0 rows)', test.rows($$delete from public.time_entries where id = test.entry11(test.w('e2'))$$) = 0);
select test.ok('BUG-TS-05 The historical entry is kept unchanged', (select task from public.time_entries where id = test.entry11(test.w('e2'))) = 'QA task');
reset role;
select test.err('BUG-TS-05 The database trigger refuses even when RLS is bypassed',
  $$select set_config('request.jwt.claim.sub', test.w('e2')::text, true); update public.time_entries set task = 'x' where id = test.entry11(test.w('e2'))$$, 'Time tracking is not switched on');
select test.login(test.w('e2')); set role authenticated;
select test.ok('BUG-TS-05 The day is not reported as editable', not public.timesheet_day_editable(auth.uid(), public.org_today()));
reset role; select test.login(test.v('a1')); set role authenticated;
select test.noerr('Setup: time tracking back on', $$update public.profiles set tracks_time = true where id = test.w('e2')$$);

-- ===================================================================== PRIVACY (EXTRA-003, PRJ-07, SEC-02)
reset role; select test.login(test.w('e1')); set role authenticated;
select test.err('EXTRA-003 Another employee''s working minutes are not available', $$select public.employee_working_minutes_between(test.w('e2'), date '2027-01-04', date '2027-01-08')$$, 'Not allowed');
select test.err('EXTRA-003 Another employee''s day details are not available', $$select * from public.person_days(test.w('e2'), date '2027-01-04', date '2027-01-08')$$, 'Not allowed');
select test.err('EXTRA-003 Another employee''s backdating window is not available', $$select public.timesheet_date_open(test.w('e2'), public.org_today())$$, 'Not allowed');
select test.err('EXTRA-003 The raw per-person helpers are no longer callable by app users', $$select public.employee_leave_minutes(test.w('e2'), public.org_today())$$, 'permission denied');
select test.noerr('EXTRA-003 Own figures still work', $$select public.employee_working_minutes_between(auth.uid(), date '2027-01-04', date '2027-01-08')$$);
select test.ok('PRJ-07 An Employee sees no project effort totals', (select count(*) from public.project_hours()) = 0);
reset role; select test.login(test.w('b7')); set role authenticated;
select test.noerr('EXTRA-003 The assigned Manager sees a report''s figures', $$select * from public.person_days(test.w('e1'), date '2027-01-04', date '2027-01-08')$$);
reset role; select test.login(test.v('9b')); set role authenticated;
select test.ok('PRJ-07 A Project Manager sees totals only for their own projects',
  exists (select 1 from public.project_hours()) and not exists (select 1 from public.project_hours() h join public.projects p on p.id = h.project_id where p.pm_id <> auth.uid()));
reset role; select test.login(test.v('9a')); set role authenticated;
select test.ok('PRJ-07 HR keeps organisation-wide totals', (select count(*) from public.project_hours()) >= 1);

-- ===================================================================== SETTINGS (BUG-FM-01/03, BUG-ST-*)
reset role; select test.login(test.v('a1')); set role authenticated;
select test.err('BUG-FM-03 A blank organisation name is refused (no silent default)', $$update public.org_settings set org_name = '   ' where id$$, 'organisation name is required');
select test.err('BUG-FM-03 An over-long organisation name is refused', $$update public.org_settings set org_name = repeat('o', 121) where id$$, '120 characters');
select test.err('BUG-ST-03 An invalid time zone is refused by the database', $$update public.org_settings set timezone = 'Mars/Base' where id$$, 'time zone is not valid');
select test.ok('BUG-FM-03 The organisation name is unchanged', (select org_name from public.org_settings) = 'U10 Co');
select test.err('ADM-04 An over-long name is refused, not truncated', $$update public.profiles set full_name = repeat('n', 121) where id = test.w('e5')$$, '120 characters');
select test.err('ADM-04 A blank name is refused', $$update public.profiles set full_name = '  ' where id = test.w('e5')$$, 'full name is required');
select test.ok('ADM-03 Exact email lookup ignores case and spaces', public.admin_email_in_use('  EMP11@U10.TEST '));
select test.ok('ADM-03 Exact email lookup does not treat _ or % as wildcards', not public.admin_email_in_use('emp_1@u10.test') and not public.admin_email_in_use('emp%'));
select test.ok('ADM-02 Account impact lists the Manager''s reports', (select direct_reports from public.admin_account_impacts() where profile_id = test.w('b7')) >= 5);
reset role; select test.login(test.w('e1')); set role authenticated;
select test.err('ADM-03 Only the System Administrator may look up emails', $$select public.admin_email_in_use('emp11@u10.test')$$, 'Not allowed');
select test.err('ADM-02 Only the System Administrator may see account impact', $$select * from public.admin_account_impacts()$$, 'Not allowed');
select test.ok('BUG-DB-09 my_approver() returns the assigned Manager', (select approver_id = test.w('b7') and valid from public.my_approver()));

reset role; select test.login(test.v('9a')); set role authenticated;
select test.err('BUG-ST-06 A blank holiday name is refused', $$insert into public.holidays(holiday_date, name) values (date '2027-10-01', '  ')$$, 'holiday name is required');
select test.err('BUG-ST-05 A personal schedule cannot be given to the CEO', $$select public.set_employee_schedule(test.v('f1'), '2027-01-01', '{1,2,3,4,5}', 540, 780, 840, 1080, '')$$, 'cannot be assigned');
select test.err('BUG-ST-05 …or to the System Administrator', $$select public.set_employee_schedule(test.v('a1'), '2027-01-01', '{1,2,3,4,5}', 540, 780, 840, 1080, '')$$, 'cannot be assigned');
select test.noerr('BUG-ST-02 A historical schedule correction is still possible (audited)',
  $$select public.set_employee_schedule(test.w('e5'), date '2026-11-02', '{1,2,3,4,5}', 540, 780, 840, 1080, 'correction')$$);
select test.err('BUG-ST-02 A schedule already in effect cannot be deleted',
  $$select public.clear_employee_schedule((select id from public.employee_work_schedules where user_id = test.w('e5') and effective_from = date '2026-11-02'))$$, 'cannot be removed');
select test.noerr('BUG-ST-02 A future schedule can still be removed', $$select public.clear_employee_schedule(public.set_employee_schedule(test.w('e5'), date '2027-09-06', '{1,2,3,4,5}', 540, 780, 840, 1080, 'future'))$$);
select test.err('BUG-FM-01 A policy without an explicit allowance is refused',
  $$select public.save_leave_policies((select jsonb_agg(case when type = 'casual' then jsonb_build_object('type', type, 'note', note) else jsonb_build_object('type', type, 'days_per_year', days_per_year, 'note', note) end) from public.leave_policies))$$,
  'allowance in days, or must be marked as unlimited');
select test.err('BUG-FM-01 Quarter days are refused', $$select public.save_leave_policies((select jsonb_agg(jsonb_build_object('type', type, 'days_per_year', case when type = 'casual' then 2.25 else days_per_year end, 'note', note)) from public.leave_policies))$$, 'whole or half days');
select test.ok('BUG-ST-07 Policy impact lists people already over a reduced allowance',
  exists (select 1 from public.leave_policy_impact('[{"type":"casual","days_per_year":0}]'::jsonb) where type = 'casual' and employees_over >= 1));
select test.noerr('BUG-ST-06 Holiday impact preview', $$select * from public.holiday_change_impact(array[test.d11(5) + 1])$$);
select test.ok('BUG-ST-01 Schedule impact preview flags a historical date', (public.schedule_change_impact(test.w('e1'), date '2026-01-01') ->> 'historical')::boolean);
reset role; select test.login(test.w('e1')); set role authenticated;
select test.err('BUG-ST-07 Employees cannot run the policy impact report', $$select * from public.leave_policy_impact('[]'::jsonb)$$, 'Not allowed');

-- ===================================================================== PROJECTS (PRJ-03/04)
reset role; select test.logout();
select test.err('PRJ-03 A deadline before the start date is refused',
  $$insert into public.projects(code, name, start_date, deadline) values ('PRJBAD', 'Bad dates', '2027-05-01', '2027-04-01')$$, 'deadline cannot be before');
select test.err('PRJ-04 An over-long project name is refused', $$insert into public.projects(code, name) values ('PRJLONG', repeat('p', 121))$$, '120 characters');
select test.err('PRJ-04 A blank project name is refused', $$insert into public.projects(code, name) values ('PRJBLANK', '   ')$$, 'project name is required');

-- ===================================================================== CANCELLATION TEXT (BUG-FM-06)
select test.login(test.w('e1')); set role authenticated;
select test.err('BUG-FM-06 An over-long cancellation reason is refused, not truncated',
  $$select public.request_leave_cancellation(test.lv10(test.w('e1'), test.d11(6)), repeat('c', 1001))$$, '1000 characters');

-- ===================================================================== SECURITY HYGIENE (SEC-*)
reset role; select test.logout();
select test.ok('SEC-03 Every SECURITY DEFINER function added or replaced by 0011 pins search_path',
  not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.prosecdef
                and not exists (select 1 from unnest(p.proconfig) c where c like 'search_path=%')));
select test.ok('SEC-04 Operator-only 0011 functions are not executable by app users',
  not has_function_privilege('authenticated', 'public.qa_0011_preflight()', 'execute')
  and not has_function_privilege('authenticated', 'public.operator_correct_leave_consumption(uuid,integer,numeric,text)', 'execute')
  and has_function_privilege('service_role', 'public.qa_0011_preflight()', 'execute'));
select test.ok('SEC-04 Anonymous users cannot call any 0011 RPC',
  not has_function_privilege('anon', 'public.decide_leave(uuid,text,text,integer)', 'execute')
  and not has_function_privilege('anon', 'public.decide_timesheet_day(uuid,date,text,text,integer)', 'execute')
  and not has_function_privilege('anon', 'public.leave_request_preview(leave_type,date,date,text,uuid)', 'execute')
  and not has_function_privilege('anon', 'public.admin_email_in_use(text)', 'execute')
  and not has_function_privilege('anon', 'public.person_days(uuid,date,date)', 'execute'));
select test.ok('SEC-04 Internal helpers are not callable by app users',
  not has_function_privilege('authenticated', 'public._snapshot_leave_consumption(uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.employee_leave_days(uuid,date,date,text,integer)', 'execute')
  and not has_function_privilege('authenticated', 'public._lock_worktime(uuid)', 'execute'));
select test.ok('SEC-06 RLS stays enabled on every public table',
  not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
              where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity));
select test.noerr('DB-UPG The operator reconciliation report runs', $$select * from public.qa_0011_preflight()$$);
select test.ok('BUG-TS-09 Editing deadlines use the real clock after the lock',
  pg_get_functiondef('public.time_entry_daily_rules()'::regprocedure) like '%clock_timestamp() >= s.edit_until%'
  and pg_get_functiondef('public.timesheet_day_editable(uuid,date)'::regprocedure) like '%clock_timestamp() < s.edit_until%');
select test.ok('PRESERVE The 30-minute leave edit window is unchanged',
  pg_get_functiondef('public.leave_before_write()'::regprocedure) like '%interval ''30 minutes''%');

reset role;
\o
\echo ===== UPDATE 0011 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more update 0011 tests failed.';
  end if;
end $$;
