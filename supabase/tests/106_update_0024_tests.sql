-- LOCAL TEST ONLY. Run on a throwaway database with 0001 ... 0024 and 30_test_helpers.sql.
-- STLA-M070 uses the real HR RPC; it NEVER calls sync_leave_time_records after a schedule edit.
do $guard$ begin
  if to_regclass('test.results') is null
     or exists (select 1 from pg_roles where rolname in ('supabase_admin', 'supabase_auth_admin')) then
    raise exception 'Run this test only against the temporary local test database.';
  end if;
end $guard$;
\o /dev/null
truncate test.results;
select test.logout();
create or replace function test.g24(p text) returns uuid language sql immutable as $$
  select ('24000000-0000-0000-0000-0000000000' || p)::uuid $$;
create or replace function test.m24(n int) returns date language sql stable as $$
  select public.org_today() + ((8 - extract(isodow from public.org_today())::int) % 7) + n * 7 $$;
grant usage on schema test to authenticated, service_role;
grant execute on function test.g24(text), test.m24(int) to authenticated, service_role;
grant insert, select on test.results to service_role;
grant usage on sequence test.results_n_seq to service_role;
grant execute on function test.ok(text, boolean, text) to service_role;
create temp table u24_org as select * from public.org_settings;
-- Earlier suites leave company holidays that depend on today's date; clear the test window, restore at the end.
create temp table u24_hol as select * from public.holidays where holiday_date between public.org_today() - 1 and public.org_today() + 120;
delete from public.holidays where holiday_date between public.org_today() - 1 and public.org_today() + 120;
update public.org_settings set allowed_email_domain = null where id;
insert into auth.users(id, email, raw_user_meta_data) values
  (test.g24('c1'), 'hr@u24.test', '{"full_name":"U24 HR"}'),
  (test.g24('b1'), 'manager@u24.test', '{"full_name":"U24 Manager"}'),
  (test.g24('e1'), 'one@u24.test', '{"full_name":"U24 One"}'),
  (test.g24('e2'), 'two@u24.test', '{"full_name":"U24 Two"}');
select public.operator_set_role(test.g24('c1'), 'chro', null, 'u24');
select public.operator_set_role(test.g24('b1'), 'manager', test.g24('c1'), 'u24');
select public.operator_set_role(test.g24('e1'), 'employee', test.g24('b1'), 'u24');
select public.operator_set_role(test.g24('e2'), 'employee', test.g24('b1'), 'u24');
update public.profiles set active = true, emp_no = 'U24-' || right(id::text, 2) where id::text like '24000000-%';
select test.login(test.g24('c1')); set role authenticated;
select public.set_employee_schedule(test.g24('e1'), public.org_today(), array[1,2,3,4,5]::smallint[], 510, 765, 810, 1050, 'Original schedule');
select public.set_employee_schedule(test.g24('e2'), public.org_today(), array[1,2,3,4,5]::smallint[], 510, 765, 810, 1050, 'Other employee');
-- A later effective override must still win after an earlier schedule is changed.
select public.set_employee_schedule(test.g24('e1'), test.m24(4), array[1,2,3,4,5]::smallint[], 480, 720, 780, 1020, 'Later override');
reset role; select test.logout();
set role service_role;
select public.calendar_connection_save(test.g24('e1'), 'google_calendar', 'one@u24.test', 'sub-1', 'openid email https://www.googleapis.com/auth/calendar.events.owned', 'v1.a.1', 'v1.r.1', now() + interval '1 hour');
select public.calendar_leave_write_set(test.g24('e1'), 'google_calendar', true, true);
select public.calendar_connection_save(test.g24('e2'), 'google_calendar', 'two@u24.test', 'sub-2', 'openid email https://www.googleapis.com/auth/calendar.events.owned', 'v1.a.2', 'v1.r.2', now() + interval '1 hour');
select public.calendar_leave_write_set(test.g24('e2'), 'google_calendar', true, true);
reset role;
-- The normal submission and manager approval workflow creates the absence snapshots and jobs.
select test.login(test.g24('e1')); set role authenticated;
insert into public.leave_requests(user_id, type, start_date, end_date, half, reason, status) values
  (auth.uid(), 'annual', test.m24(1), test.m24(1), 'AM', 'Before the effective date', 'pending'),
  (auth.uid(), 'annual', test.m24(2), test.m24(2), 'AM', 'Morning leave', 'pending'),
  (auth.uid(), 'annual', test.m24(2)+1, test.m24(2)+1, 'PM', 'Afternoon leave', 'pending'),
  (auth.uid(), 'annual', test.m24(2)+2, test.m24(2)+2, 'none', 'Full day leave', 'pending'),
  (auth.uid(), 'annual', test.m24(4), test.m24(4), 'AM', 'After the later override', 'pending');
reset role; select test.logout();
select test.login(test.g24('e2')); set role authenticated;
insert into public.leave_requests(user_id, type, start_date, end_date, half, reason, status) values
  (auth.uid(), 'annual', test.m24(2), test.m24(2), 'AM', 'Other employee leave', 'pending');
reset role; select test.logout();
select test.login(test.g24('b1')); set role authenticated;
select public.decide_leave(id, 'approved', '', revision) from public.leave_requests where user_id in (test.g24('e1'), test.g24('e2')) order by start_date;
reset role; select test.logout();
set role service_role;
select public.leave_calendar_complete(id, true, 'u24-' || id) from public.leave_calendar_claim(100, test.g24('e1'));
select public.leave_calendar_complete(id, true, 'u24-' || id) from public.leave_calendar_claim(100, test.g24('e2'));
reset role;
-- Snapshot entire rows: even approval-time minutes, timestamps and audit provenance must survive.
create temp table u24_absence as select * from public.leave_time_records where user_id = test.g24('e1');
create temp table u24_consumption as select * from public.leave_consumption where user_id = test.g24('e1');
create temp table u24_requests as select * from public.leave_requests where user_id = test.g24('e1');
create temp table u24_events as select * from public.leave_calendar_events where user_id in (test.g24('e1'), test.g24('e2'));

select test.login(test.g24('c1')); set role authenticated;
select public.set_employee_schedule(test.g24('e1'), test.m24(2), array[1,2,3,4,5]::smallint[], 540, 720, 780, 1020, 'Move the half-day times');
reset role; select test.logout();
select test.ok('M070 HR schedule save alone requeues AM with 09:00-12:00',
  (select sync_status = 'pending' and start_min = 540 and end_min = 720 from public.leave_calendar_events where user_id = test.g24('e1') and work_date = test.m24(2)));
select test.ok('M070 HR schedule save alone requeues PM with 13:00-17:00',
  (select sync_status = 'pending' and start_min = 780 and end_min = 1020 from public.leave_calendar_events where user_id = test.g24('e1') and work_date = test.m24(2)+1));
select test.ok('M070 existing outbox rows and Google event IDs are reused',
  (select count(*) = 6 from public.leave_calendar_events where user_id in (test.g24('e1'), test.g24('e2')))
  and not exists (select 1 from public.leave_calendar_events e join u24_events b using(id) where e.google_event_id is distinct from b.google_event_id));
select test.ok('M070 earlier dates, later overrides, full days and other employees stay synced',
  (select count(*) = 4 and bool_and(sync_status = 'synced') from public.leave_calendar_events
   where (user_id = test.g24('e1') and work_date in (test.m24(1), test.m24(2)+2, test.m24(4))) or user_id = test.g24('e2')));
select test.ok('M070 approved absence records including minutes are byte-for-byte unchanged',
  not exists ((select * from public.leave_time_records where user_id = test.g24('e1') except select * from u24_absence)
    union all (select * from u24_absence except select * from public.leave_time_records where user_id = test.g24('e1'))));
select test.ok('M070 approved consumption and requests are unchanged',
  not exists ((select * from public.leave_consumption where user_id = test.g24('e1') except select * from u24_consumption)
    union all (select * from u24_consumption except select * from public.leave_consumption where user_id = test.g24('e1')))
  and not exists ((select * from public.leave_requests where user_id = test.g24('e1') except select * from u24_requests)
    union all (select * from u24_requests except select * from public.leave_requests where user_id = test.g24('e1'))));
set role service_role;
create temp table u24_claim as select * from public.leave_calendar_claim(100, test.g24('e1'));
select test.ok('M070 worker gets exactly the two changed windows and existing Google IDs',
  (select count(*) = 2 and bool_and(google_event_id is not null and desired_state = 'present') from u24_claim));
select public.leave_calendar_complete(id, true, google_event_id) from u24_claim;
select test.ok('M070 second worker sweep has no duplicate work', (select count(*) = 0 from public.leave_calendar_claim(100, test.g24('e1'))));
reset role;

-- Removing the future override restores the effective original windows, through the HR RPC.
select test.login(test.g24('c1')); set role authenticated;
select public.clear_employee_schedule((select id from public.employee_work_schedules where user_id = test.g24('e1') and effective_from = test.m24(2)));
reset role; select test.logout();
select test.ok('M070 restoring the schedule requeues the original AM/PM windows',
  (select sync_status = 'pending' and start_min = 510 and end_min = 765 from public.leave_calendar_events where user_id = test.g24('e1') and work_date = test.m24(2))
  and (select sync_status = 'pending' and start_min = 810 and end_min = 1050 from public.leave_calendar_events where user_id = test.g24('e1') and work_date = test.m24(2)+1));
set role service_role;
select public.leave_calendar_complete(id, true, google_event_id) from public.leave_calendar_claim(100, test.g24('e1'));
reset role;

-- A claimed job must stay owned while a schedule is changed. Its old completion requeues it.
update public.leave_calendar_events set sync_status = 'pending', next_attempt_at = now()
 where user_id = test.g24('e1') and work_date = test.m24(2);
set role service_role;
create temp table u24_inflight as select * from public.leave_calendar_claim(1, test.g24('e1'));
reset role;
select test.login(test.g24('c1')); set role authenticated;
select public.set_employee_schedule(test.g24('e1'), test.m24(2), array[1,2,3,4,5]::smallint[], 555, 735, 795, 1035, 'Change during sync');
reset role; select test.logout();
select test.ok('M070 schedule edit preserves the in-flight worker lock',
  (select sync_status = 'working' and locked_at is not null from public.leave_calendar_events where user_id = test.g24('e1') and work_date = test.m24(2)));
set role service_role;
select test.ok('M070 another worker cannot claim the in-flight day',
  not exists (select 1 from public.leave_calendar_claim(100, test.g24('e1')) where work_date = test.m24(2)));
select public.leave_calendar_complete(id, true, google_event_id) from u24_inflight;
reset role;
select test.ok('M070 old worker success leaves the changed window pending, not falsely synced',
  (select sync_status = 'pending' and start_min = 555 and end_min = 735 and google_event_id is not null from public.leave_calendar_events where user_id = test.g24('e1') and work_date = test.m24(2)));
set role service_role;
select public.leave_calendar_complete(id, true, google_event_id) from public.leave_calendar_claim(100, test.g24('e1'));
reset role;

-- A note-only save must not requeue already-correct events.
select test.login(test.g24('c1')); set role authenticated;
select public.set_employee_schedule(test.g24('e1'), test.m24(2), array[1,2,3,4,5]::smallint[], 555, 735, 795, 1035, 'Only the note changes');
reset role; select test.logout();
select test.ok('M070 same effective times are idempotent',
  (select sync_status = 'synced' from public.leave_calendar_events where user_id = test.g24('e1') and work_date = test.m24(2)));

-- If the new AM session is empty, keep the old event and make the discrepancy visible.
select test.login(test.g24('c1')); set role authenticated;
select public.set_employee_schedule(test.g24('e1'), test.m24(2), array[1,2,3,4,5]::smallint[], 540, 540, 600, 1020, 'Empty morning needs review');
reset role; select test.logout();
select test.ok('M070 empty session is flagged for review and retains the event ID',
  (select sync_status = 'failed' and last_error = 'schedule_session_empty' and google_event_id is not null from public.leave_calendar_events where user_id = test.g24('e1') and work_date = test.m24(2)));
select test.login(test.g24('e1')); set role authenticated;
select public.leave_calendar_retry((select id from public.leave_requests where user_id = auth.uid() and start_date = test.m24(2)));
reset role; select test.logout();
set role service_role;
select test.ok('M070 retry cannot send an invalid session to Google',
  not exists (select 1 from public.leave_calendar_claim(100, test.g24('e1')) where work_date = test.m24(2)));
reset role;

-- Opt-out and user-requested event removal remain authoritative.
update public.leave_calendar_events set desired_state = 'absent', sync_status = 'pending'
 where user_id = test.g24('e1') and work_date = test.m24(2)+1;
select test.login(test.g24('e2')); set role authenticated;
select public.set_leave_calendar_sync(false);
reset role; select test.logout();
select test.login(test.g24('c1')); set role authenticated;
select public.set_employee_schedule(test.g24('e1'), test.m24(2), array[1,2,3,4,5]::smallint[], 540, 720, 780, 1020, 'Restore valid times');
select public.set_employee_schedule(test.g24('e2'), test.m24(2), array[1,2,3,4,5]::smallint[], 540, 720, 780, 1020, 'Changed while opted out');
reset role; select test.logout();
select test.ok('M070 schedule change never resurrects a pending deletion',
  (select desired_state = 'absent' from public.leave_calendar_events where user_id = test.g24('e1') and work_date = test.m24(2)+1));
select test.ok('M070 schedule change respects calendar opt-out',
  (select sync_status = 'synced' and start_min = 510 and end_min = 765 from public.leave_calendar_events where user_id = test.g24('e2') and work_date = test.m24(2)));
select test.ok('M070 approved absence snapshots still match after all schedule changes',
  not exists ((select * from public.leave_time_records where user_id = test.g24('e1') except select * from u24_absence)
    union all (select * from u24_absence except select * from public.leave_time_records where user_id = test.g24('e1'))));
select test.ok('M070 internal schedule refresh helper is not browser callable',
  coalesce(not has_function_privilege('authenticated', to_regprocedure('public._leave_calendar_refresh_schedule(uuid,date)'), 'execute'), false)
  and coalesce(not has_function_privilege('anon', to_regprocedure('public._leave_calendar_refresh_schedule(uuid,date)'), 'execute'), false));

-- The company-default path applies only when no employee override is effective.
-- E2 is opted out while its overrides are removed, then explicitly opts back in.
select test.login(test.g24('c1')); set role authenticated;
select public.clear_employee_schedule(id) from public.employee_work_schedules where user_id = test.g24('e2') order by effective_from desc;
reset role; select test.logout();
select test.login(test.g24('e2')); set role authenticated;
select public.set_leave_calendar_sync(true);
reset role; select test.logout();
set role service_role;
select public.leave_calendar_complete(id, true, coalesce(google_event_id, 'u24-' || id)) from public.leave_calendar_claim(100, test.g24('e2'));
reset role;
update public.org_settings set day_start_min = 600, break_start_min = 750, break_end_min = 810, day_end_min = 1080 where id;
select test.ok('M070 company-default schedule changes refresh employees without overrides',
  (select sync_status = 'pending' and start_min = 600 and end_min = 750 from public.leave_calendar_events where user_id = test.g24('e2') and work_date = test.m24(2)));
select test.ok('M070 company-default changes preserve effective personal override times',
  (select start_min = 540 and end_min = 720 from public.leave_calendar_events where user_id = test.g24('e1') and work_date = test.m24(2)));
update public.org_settings o set work_days = b.work_days, day_start_min = b.day_start_min,
  break_start_min = b.break_start_min, break_end_min = b.break_end_min, day_end_min = b.day_end_min from u24_org b where o.id;

-- Active permissions are still required, even if a stale event was previously synced.
set role service_role;
select public.leave_calendar_complete(id, true, google_event_id) from public.leave_calendar_claim(100, test.g24('e2'));
select public.calendar_leave_write_set(test.g24('e2'), 'google_calendar', false, false);
reset role;
create temp table u24_permission_before as select * from public.leave_calendar_events where user_id = test.g24('e2');
select test.login(test.g24('c1')); set role authenticated;
select public.set_employee_schedule(test.g24('e2'), test.m24(2), array[1,2,3,4,5]::smallint[], 555, 735, 795, 1035, 'Without Google permission');
reset role; select test.logout();
select test.ok('M070 schedule change does not queue writes without Google permission',
  not exists ((select * from public.leave_calendar_events where user_id = test.g24('e2') except select * from u24_permission_before)
    union all (select * from u24_permission_before except select * from public.leave_calendar_events where user_id = test.g24('e2'))));
update public.org_settings o set allowed_email_domain = b.allowed_email_domain from u24_org b where o.id;
insert into public.holidays select * from u24_hol on conflict do nothing;
\o
\echo ===== UPDATE 0024 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end result, name, detail from test.results order by n;
select count(*) filter (where pass) passed, count(*) filter (where not pass) failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more UPDATE 0024 tests failed.';
  end if;
end $$;
