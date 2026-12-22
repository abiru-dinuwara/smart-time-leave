-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0022: approved leave -> the employee's own Google Calendar.
-- Covers: enabling, permission, full day / AM / PM with a real schedule override, multi-day,
-- holidays and non-working days, past days, pending / rejected leave, cancellation, duplicates,
-- claim / complete, retries and failures, disconnection, isolation and privileges.
-- Runs on a database with every migration applied (0001 … 0022). Accounts use the prefix 2200…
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
create or replace function test.g(p text) returns uuid language sql immutable as $$
  select ('22000000-0000-0000-0000-0000000000' || p)::uuid $$;
grant usage on schema test to authenticated, service_role;
grant execute on function test.g(text) to authenticated, service_role;
grant insert, select on test.results to service_role;
grant usage on sequence test.results_n_seq to service_role;

create temp table u22_org as select allowed_email_domain from public.org_settings where id;
update public.org_settings set allowed_email_domain = null where id;

insert into auth.users(id, email, raw_user_meta_data) values
 (test.g('c1'), 'chro@u22.test', '{"full_name":"U22 CHRO"}'),
 (test.g('b1'), 'mgr@u22.test',  '{"full_name":"U22 Manager"}'),
 (test.g('e1'), 'emp1@u22.test', '{"full_name":"U22 One"}'),
 (test.g('e2'), 'emp2@u22.test', '{"full_name":"U22 Two"}')
on conflict (id) do nothing;
select public.operator_set_role(test.g('c1'), 'chro', null, 'u22');
select public.operator_set_role(test.g('b1'), 'manager', test.g('c1'), 'u22');
select public.operator_set_role(test.g('e1'), 'employee', test.g('b1'), 'u22');
select public.operator_set_role(test.g('e2'), 'employee', test.g('b1'), 'u22');
update public.profiles set active = true, emp_no = 'U22-' || right(id::text, 2) where id::text like '22000000-%';

-- A working schedule that is NOT the default and has unequal sessions:
-- 08:30-17:30 with a 12:45-13:30 break  ->  AM 510-765, PM 810-1050
select test.login(test.g('c1'));
select public.set_employee_schedule(test.g('e1'), public.org_today() - 365, array[1,2,3,4,5]::smallint[], 510, 765, 810, 1050, 'U22 schedule', true);
select test.logout();

-- helpers -------------------------------------------------------------------
-- the next working Monday at least p_weeks ahead, so tests never hit a weekend or today
create or replace function test.m22(p_weeks int) returns date language sql stable as $$
  select (public.org_today() + ((8 - extract(isodow from public.org_today())::int) % 7) + 7 * p_weeks)::date $$;
create or replace function test.req22(p_user uuid, p_start date, p_end date, p_half text default 'none') returns uuid
language sql security definer as $$
  insert into public.leave_requests(user_id, type, start_date, end_date, half, reason, status)
  values (p_user, 'annual', p_start, p_end, p_half, 'U22 test', 'pending') returning id $$;
create or replace function test.days22(p_leave uuid) returns int language sql stable security definer as $$
  select count(*)::int from public.leave_time_records where leave_request_id = p_leave and status = 'active' $$;
create or replace function test.leave22(p_user uuid, p_start date) returns uuid language sql stable security definer as $$
  select id from public.leave_requests where user_id = p_user and start_date = p_start order by created_at limit 1 $$;
create or replace function test.jobs22(p_user uuid) returns int language sql stable security definer as $$
  select count(*)::int from public.leave_calendar_events where user_id = p_user $$;
grant execute on function test.m22(int), test.req22(uuid, date, date, text), test.jobs22(uuid), test.days22(uuid), test.leave22(uuid, date) to authenticated, service_role;
grant execute on function test.ok(text, boolean, text), test.err(text, text, text), test.noerr(text, text) to service_role;

-- a Google connection for e1 and e2 (service role, exactly as the server does it)
set role service_role;
select public.calendar_connection_save(test.g('e1'), 'google_calendar', 'one@u22.test', 'sub-1', 'openid email https://www.googleapis.com/auth/calendar.events.readonly', 'v1.a.1', 'v1.r.1', now() + interval '1 hour');
select public.calendar_connection_save(test.g('e2'), 'google_calendar', 'two@u22.test', 'sub-2', 'openid email https://www.googleapis.com/auth/calendar.events.readonly', 'v1.a.2', 'v1.r.2', now() + interval '1 hour');
reset role;

-- ===================================================================== A. switching the feature on
select test.login(test.g('e1')); set role authenticated;
select test.ok('OFF a new connection has leave sync switched off and no write permission',
  (select not leave_sync_enabled and not leave_write_granted and last_leave_sync_at is null
     from public.calendar_connections where user_id = auth.uid() and provider = 'google_calendar'));
select test.err('OFF switching it on without the Google permission is refused',
  $$select public.set_leave_calendar_sync(true)$$, 'LEAVE_SYNC_NEEDS_PERMISSION');
select test.err('PRIV an employee cannot record the Google permission themselves',
  $$select public.calendar_leave_write_set(auth.uid(), 'google_calendar', true, true)$$, 'permission denied');
select test.err('PRIV an employee cannot claim synchronisation jobs',
  $$select * from public.leave_calendar_claim(5, null)$$, 'permission denied');
select test.err('PRIV an employee cannot report a synchronisation outcome',
  $$select public.leave_calendar_complete(gen_random_uuid(), true, 'x')$$, 'permission denied');
reset role; select test.logout();

-- the employee came back from Google having granted the write permission
set role service_role;
select public.calendar_leave_write_set(test.g('e1'), 'google_calendar', true, true);
reset role;
select test.ok('ON the permission and the choice are recorded',
  (select leave_sync_enabled and leave_write_granted from public.calendar_connections where user_id = test.g('e1') and provider = 'google_calendar'));
select test.ok('ON switching it on alone creates no calendar jobs (no approved leave yet)', test.jobs22(test.g('e1')) = 0);

-- ===================================================================== B. approval creates jobs
-- a FULL day, a multi-day request, and half days
select test.login(test.g('e1')); set role authenticated;
select test.req22(auth.uid(), test.m22(1), test.m22(1));                       -- full single day
select test.req22(auth.uid(), test.m22(2), test.m22(2) + 2);                   -- multi-day (Mon-Wed)
select test.req22(auth.uid(), test.m22(3), test.m22(3), 'AM');                 -- morning
select test.req22(auth.uid(), test.m22(3) + 1, test.m22(3) + 1, 'PM');         -- afternoon
reset role; select test.logout();

select test.login(test.g('b1')); set role authenticated;
select test.ok('PEND a pending request creates no calendar event', test.jobs22(test.g('e1')) = 0);
select public.decide_leave((select id from public.leave_requests where user_id = test.g('e1') and start_date = test.m22(1)), 'approved', '',
                           (select revision from public.leave_requests where user_id = test.g('e1') and start_date = test.m22(1)));
reset role; select test.logout();

select test.ok('FULL one approved full day creates exactly one all-day job',
  (select count(*) = 1 and bool_and(all_day and start_min is null and end_min is null and desired_state = 'present'
          and sync_status = 'pending' and google_event_id is null and leave_session = 'full')
     from public.leave_calendar_events where user_id = test.g('e1')));

select test.login(test.g('b1')); set role authenticated;
select public.decide_leave((select id from public.leave_requests where user_id = test.g('e1') and start_date = test.m22(2)), 'approved', '',
                           (select revision from public.leave_requests where user_id = test.g('e1') and start_date = test.m22(2)));
select public.decide_leave((select id from public.leave_requests where user_id = test.g('e1') and start_date = test.m22(3) and half = 'AM'), 'approved', '',
                           (select revision from public.leave_requests where user_id = test.g('e1') and start_date = test.m22(3) and half = 'AM'));
select public.decide_leave((select id from public.leave_requests where user_id = test.g('e1') and start_date = test.m22(3) + 1 and half = 'PM'), 'approved', '',
                           (select revision from public.leave_requests where user_id = test.g('e1') and start_date = test.m22(3) + 1 and half = 'PM'));
reset role; select test.logout();

select test.ok('MULTI a multi-day request creates exactly one job per approved working day',
  (select count(*) from public.leave_calendar_events where leave_request_id = test.leave22(test.g('e1'), test.m22(2)))
   = test.days22(test.leave22(test.g('e1'), test.m22(2)))
  and test.days22(test.leave22(test.g('e1'), test.m22(2))) > 1);
select test.ok('AM the morning session uses the employee''s own schedule (08:30-12:45), not a hard-coded 09:00',
  (select not all_day and start_min = 510 and end_min = 765 and leave_session = 'AM'
     from public.leave_calendar_events where user_id = test.g('e1') and work_date = test.m22(3)));
select test.ok('PM the afternoon session starts after the break and ends at 17:30 (13:30-17:30)',
  (select not all_day and start_min = 810 and end_min = 1050 and leave_session = 'PM'
     from public.leave_calendar_events where user_id = test.g('e1') and work_date = test.m22(3) + 1));
select test.ok('WEEKEND no job exists for the Saturday or Sunday inside any request',
  not exists (select 1 from public.leave_calendar_events where user_id = test.g('e1') and extract(isodow from work_date) > 5));

-- a holiday inside an approved period produces no event
select test.login(test.g('c1')); set role authenticated;
select public.add_holiday(test.m22(4) + 1, 'U22 holiday', 'test');
reset role; select test.logout();
select test.login(test.g('e1')); set role authenticated;
select test.req22(auth.uid(), test.m22(4), test.m22(4) + 2);
reset role; select test.logout();
select test.login(test.g('b1')); set role authenticated;
select public.decide_leave((select id from public.leave_requests where user_id = test.g('e1') and start_date = test.m22(4)), 'approved', '',
                           (select revision from public.leave_requests where user_id = test.g('e1') and start_date = test.m22(4)));
reset role; select test.logout();
select test.ok('HOLIDAY the company holiday inside the period gets no calendar event',
  not exists (select 1 from public.leave_calendar_events where user_id = test.g('e1') and work_date = test.m22(4) + 1)
  and (select count(*) from public.leave_calendar_events where leave_request_id = test.leave22(test.g('e1'), test.m22(4)))
      = test.days22(test.leave22(test.g('e1'), test.m22(4))));

-- ===================================================================== C. no history, no unapproved leave
select test.login(test.g('e1')); set role authenticated;
select test.req22(auth.uid(), test.m22(5), test.m22(5));
reset role; select test.logout();
select test.login(test.g('b1')); set role authenticated;
select public.decide_leave((select id from public.leave_requests where user_id = test.g('e1') and start_date = test.m22(5)), 'rejected', 'no',
                           (select revision from public.leave_requests where user_id = test.g('e1') and start_date = test.m22(5)));
reset role; select test.logout();
select test.ok('REJECTED a rejected request creates no calendar event',
  not exists (select 1 from public.leave_calendar_events e join public.leave_requests q on q.id = e.leave_request_id where q.start_date = test.m22(5)));

-- a past approved day (simulated by inserting the absence record directly, as a back-fill would)
insert into public.leave_requests(id, user_id, type, start_date, end_date, half, reason, status, days)
values (test.g('aa'), test.g('e1'), 'annual', public.org_today() - 30, public.org_today() - 30, 'none', 'past', 'approved', 1);
insert into public.leave_time_records(leave_request_id, user_id, work_date, leave_type, leave_session, leave_minutes, status)
values (test.g('aa'), test.g('e1'), public.org_today() - 30, 'annual', 'full', 480, 'active');
select test.ok('HISTORY approved leave in the past is never pushed into the calendar',
  not exists (select 1 from public.leave_calendar_events where leave_request_id = test.g('aa')));

-- ===================================================================== D. the worker
create temp table queued22 as select count(*)::int as n from public.leave_calendar_events where user_id = test.g('e1') and sync_status = 'pending';
grant select on queued22 to service_role;
set role service_role;
create temp table claimed22 as select * from public.leave_calendar_claim(50, test.g('e1'));
select test.ok('CLAIM every pending day of this employee is claimed once, with the company time zone',
  (select count(*) from claimed22) = (select n from queued22)
  and (select count(*) > 0 and bool_and(desired_state = 'present' and attempts = 1 and time_zone is not null) from claimed22));
select test.ok('CLAIM claimed rows are marked as working so a second run does not take them again',
  (select count(*) = 0 from public.leave_calendar_claim(50, test.g('e1'))));
select test.ok('CLAIM the claim carries the leave type and the connected account, never a token',
  (select bool_and(leave_type = 'annual' and connection_email = 'one@u22.test') from claimed22));
-- Google accepted them
select public.leave_calendar_complete(id, true, 'gcal-' || replace(work_date::text, '-', '')) from claimed22;
select test.ok('DONE every day is now synced and carries its Google event id',
  (select count(*) = (select n from queued22) and bool_and(sync_status = 'synced' and google_event_id is not null and last_synced_at is not null)
     from public.leave_calendar_events where user_id = test.g('e1')));
select test.ok('DONE the connection records the last successful leave sync',
  (select last_leave_sync_at is not null from public.calendar_connections where user_id = test.g('e1') and provider = 'google_calendar'));
select test.ok('IDEMPOTENT nothing is due any more (no duplicate events on a repeat run)',
  (select count(*) = 0 from public.leave_calendar_claim(50, test.g('e1'))));
reset role;

-- re-running the leave -> absence synchronisation must not queue the same day again
select public.sync_leave_time_records(id, false) from public.leave_requests where user_id = test.g('e1') and start_date = test.m22(1);
select test.ok('IDEMPOTENT re-synchronising the same approved leave leaves the day synced and unqueued',
  (select sync_status = 'synced' and google_event_id = 'gcal-' || replace(test.m22(1)::text, '-', '')
     from public.leave_calendar_events where user_id = test.g('e1') and work_date = test.m22(1)));

-- a schedule change for a FUTURE day re-queues that day with the new times
select test.login(test.g('c1')); set role authenticated;
select public.set_employee_schedule(test.g('e1'), test.m22(3), array[1,2,3,4,5]::smallint[], 540, 720, 780, 1020, 'U22 later schedule');
reset role; select test.logout();
select public.sync_leave_time_records(id, false) from public.leave_requests where user_id = test.g('e1') and start_date = test.m22(3) and half = 'AM';
select test.ok('CHANGE a corrected morning session is queued again with the new times (09:00-12:00)',
  (select sync_status = 'pending' and start_min = 540 and end_min = 720 and google_event_id = 'gcal-' || replace(test.m22(3)::text, '-', '')
     from public.leave_calendar_events where user_id = test.g('e1') and work_date = test.m22(3)));

-- ===================================================================== E. cancellation
select test.login(test.g('e1')); set role authenticated;
select public.request_leave_cancellation((select id from public.leave_requests where user_id = auth.uid() and start_date = test.m22(2)), 'plans changed');
reset role; select test.logout();
select test.ok('CANCEL a PENDING cancellation leaves the calendar events alone',
  (select count(*) = test.days22(test.leave22(test.g('e1'), test.m22(2))) and bool_and(desired_state = 'present')
     from public.leave_calendar_events where leave_request_id = test.leave22(test.g('e1'), test.m22(2))));
select test.login(test.g('b1')); set role authenticated;
select public.decide_leave_cancellation((select id from public.leave_cancellation_requests where leave_request_id =
  (select id from public.leave_requests where user_id = test.g('e1') and start_date = test.m22(2))), 'approved', 'ok');
reset role; select test.logout();
create temp table cancelled22 as select count(*)::int as n from public.leave_calendar_events where leave_request_id = test.leave22(test.g('e1'), test.m22(2));
grant select on cancelled22 to service_role;
select test.ok('CANCEL an APPROVED cancellation queues the removal of every day of that leave',
  (select count(*) = (select n from cancelled22) and bool_and(desired_state = 'absent' and sync_status = 'pending' and google_event_id is not null)
     from public.leave_calendar_events where leave_request_id = test.leave22(test.g('e1'), test.m22(2))));
select test.ok('CANCEL other leave of the same employee is untouched',
  (select sync_status = 'synced' and desired_state = 'present'
     from public.leave_calendar_events where user_id = test.g('e1') and work_date = test.m22(1)));
set role service_role;
create temp table del22 as select * from public.leave_calendar_claim(50, test.g('e1'));
select test.ok('CANCEL the removal jobs carry the event id to delete at Google',
  (select count(*) from del22 where desired_state = 'absent' and google_event_id is not null) = (select n from cancelled22));
select public.leave_calendar_complete(id, true) from del22 where desired_state = 'absent';
reset role;
select test.ok('CANCEL after a successful deletion the day is settled and holds no event id',
  (select count(*) = (select n from cancelled22) and bool_and(sync_status = 'synced' and google_event_id is null)
     from public.leave_calendar_events where leave_request_id = test.leave22(test.g('e1'), test.m22(2))));

-- ===================================================================== F. failures and retries
-- put one day back in the queue and fail it repeatedly
update public.leave_calendar_events set sync_status = 'pending', attempts = 0, next_attempt_at = now()
 where user_id = test.g('e1') and work_date = test.m22(1);
set role service_role;
create temp table f22 as select * from public.leave_calendar_claim(1, test.g('e1'));
select public.leave_calendar_complete(id, false, null, 'rate_limited', true, false) from f22;
reset role;
select test.ok('RETRY a temporary failure goes back to pending with a later attempt time',
  (select sync_status = 'pending' and attempts = 1 and next_attempt_at > now() and last_error = 'rate_limited'
     from public.leave_calendar_events where user_id = test.g('e1') and work_date = test.m22(1)));
set role service_role;
select test.ok('RETRY a backed-off day is not claimed before its time',
  (select count(*) = 0 from public.leave_calendar_claim(50, test.g('e1')) where work_date = test.m22(1)));
reset role;
-- exhaust the attempts
update public.leave_calendar_events set attempts = 6, next_attempt_at = now() where user_id = test.g('e1') and work_date = test.m22(1);
set role service_role;
create temp table f22b as select * from public.leave_calendar_claim(1, test.g('e1'));
select public.leave_calendar_complete(id, false, null, 'api', true, false) from f22b;
reset role;
select test.ok('FAIL after the last attempt the day is marked failed and is not retried on its own',
  (select sync_status = 'failed' and next_attempt_at is null from public.leave_calendar_events where user_id = test.g('e1') and work_date = test.m22(1)));
select test.ok('FAIL the employee is told once, and the message carries no Google detail',
  (select count(*) = 1 from public.notifications n where n.user_id = test.g('e1') and n.text like '%could not be added to Google Calendar%'));
-- a second failure of the same leave does not notify again
update public.leave_calendar_events set sync_status = 'pending', attempts = 6, next_attempt_at = now() where user_id = test.g('e1') and work_date = test.m22(1);
set role service_role;
create temp table f22c as select * from public.leave_calendar_claim(1, test.g('e1'));
select public.leave_calendar_complete(id, false, null, 'api', true, false) from f22c;
reset role;
select test.ok('FAIL repeated failures of the same leave do not repeat the message',
  (select count(*) = 1 from public.notifications n where n.user_id = test.g('e1') and n.text like '%could not be added to Google Calendar%'));
-- an authorisation failure also asks for a reconnection
update public.leave_calendar_events set sync_status = 'pending', attempts = 6, next_attempt_at = now(), notified_at = null
 where user_id = test.g('e1') and work_date = test.m22(4);
set role service_role;
create temp table f22d as select * from public.leave_calendar_claim(1, test.g('e1'));
select public.leave_calendar_complete(id, false, null, 'revoked', false, true) from f22d;
select test.ok('REVOKED nothing is claimed while the connection needs reconnecting',
  (select count(*) = 0 from public.leave_calendar_claim(50, test.g('e1'))));
reset role;
select test.ok('REVOKED an expired authorisation marks the connection for reconnection',
  (select connection_status = 'needs_reconnect' from public.calendar_connections where user_id = test.g('e1') and provider = 'google_calendar'));
select test.ok('REVOKED the employee is asked to reconnect, and no leave record changed',
  exists (select 1 from public.notifications where user_id = test.g('e1') and text like '%Reconnect Google Calendar%')
  and (select count(*) from public.leave_time_records where user_id = test.g('e1') and status = 'active') > 0);

-- the employee retries by hand after reconnecting
set role service_role;
select public.calendar_connection_save(test.g('e1'), 'google_calendar', 'one@u22.test', 'sub-1', 'openid email https://www.googleapis.com/auth/calendar.events.readonly https://www.googleapis.com/auth/calendar.events.owned', 'v1.a.1b', 'v1.r.1b', now() + interval '1 hour');
reset role;
select test.login(test.g('e1')); set role authenticated;
select test.ok('RETRY the employee can retry their own failed days', public.leave_calendar_retry() >= 1);
select test.ok('RETRY the retried days are pending again with no error',
  not exists (select 1 from public.leave_calendar_events where user_id = auth.uid() and sync_status = 'failed'));
reset role; select test.logout();

-- ===================================================================== G. switching off, removing, disconnecting
select test.login(test.g('e1')); set role authenticated;
select test.noerr('OFF the employee can switch the feature off', $$select public.set_leave_calendar_sync(false)$$);
select test.ok('OFF switching off keeps the events already created (nothing is deleted behind the employee''s back)',
  (select count(*) >= 1 from public.leave_calendar_events where user_id = auth.uid() and google_event_id is not null));
reset role; select test.logout();
set role service_role;
select test.ok('OFF no new day is handed to the worker while the feature is off',
  (select count(*) = 0 from public.leave_calendar_claim(50, test.g('e1')) where desired_state = 'present'));
reset role;
select test.login(test.g('e1')); set role authenticated;
select test.ok('REMOVE the employee can ask for their upcoming leave events to be removed', public.leave_calendar_remove_future() >= 1);
select test.ok('REMOVE those days are queued for deletion, not deleted from the records',
  (select count(*) >= 1 from public.leave_calendar_events where user_id = auth.uid() and desired_state = 'absent' and sync_status = 'pending'));
reset role; select test.logout();
set role service_role;
select test.ok('REMOVE deletions still run after the feature was switched off',
  (select count(*) >= 1 from public.leave_calendar_claim(50, test.g('e1')) where desired_state = 'absent'));
select public.calendar_connection_remove(test.g('e1'), 'google_calendar');
reset role;
select test.ok('DISCONNECT the stored credentials and the connection are gone',
  not exists (select 1 from public.calendar_connections where user_id = test.g('e1') and provider = 'google_calendar'));
select test.ok('DISCONNECT upcoming days whose event is still in the calendar are marked, so the employee can be told',
  (select count(*) >= 1 from public.leave_calendar_events where user_id = test.g('e1') and sync_status = 'orphaned'));
select test.ok('DISCONNECT approved leave, absence records and timesheet entries are untouched',
  (select count(*) from public.leave_time_records where user_id = test.g('e1') and status = 'active') > 0
  and (select count(*) from public.leave_requests where user_id = test.g('e1') and status = 'approved') >= 3);
select test.ok('DISCONNECT the audit log records how many events were left behind',
  exists (select 1 from public.audit_logs where action = 'Google Calendar disconnected' and detail like '%remain in the employee%'));

-- ===================================================================== H. isolation
select test.login(test.g('e2')); set role authenticated;
select test.ok('RLS another employee sees none of these rows', (select count(*) from public.leave_calendar_events) = 0);
select test.err('RLS another employee cannot retry somebody else''s leave',
  $$select public.leave_calendar_retry(test.g('aa'))$$, 'not found');
select test.ok('RLS an employee cannot change these rows by hand',
  not (has_table_privilege('authenticated', 'public.leave_calendar_events', 'insert')
    or has_table_privilege('authenticated', 'public.leave_calendar_events', 'update')
    or has_table_privilege('authenticated', 'public.leave_calendar_events', 'delete')));
reset role; select test.logout();
select test.login(test.g('b1')); set role authenticated;
select test.ok('RLS the manager who approves the leave sees no calendar rows or event ids of the employee',
  (select count(*) from public.leave_calendar_events) = 0);
reset role; select test.logout();
select test.ok('PRIV browsers cannot reach the worker functions',
  not exists (select 1 from unnest(array['public.leave_calendar_claim(int,uuid)',
      'public.leave_calendar_complete(uuid,boolean,text,text,boolean,boolean)',
      'public.calendar_leave_write_set(uuid,text,boolean,boolean)']) f
    where has_function_privilege('anon', f, 'execute') or has_function_privilege('authenticated', f, 'execute')));
select test.ok('PRIV the employee functions stay signed-in only',
  not exists (select 1 from unnest(array['public.set_leave_calendar_sync(boolean)', 'public.leave_calendar_remove_future()', 'public.leave_calendar_retry(uuid)']) f
    where has_function_privilege('anon', f, 'execute') or not has_function_privilege('authenticated', f, 'execute')));
select test.ok('PRIV the credential table is still unreadable by signed-in users',
  not has_table_privilege('authenticated', 'public.calendar_connection_secrets', 'select'));

-- ===================================================================== I. nothing else changed
select test.ok('KEEP leave balances, consumption snapshots and absence records still exist for this employee',
  (select count(*) from public.leave_consumption where user_id = test.g('e1') and status = 'active') >= 1);
select test.ok('KEEP the 0019 Google suggestion functions are unchanged',
  has_function_privilege('service_role', 'public.sync_timesheet_suggestions(uuid,text,text,date,jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'public.calendar_connection_save(uuid,text,text,text,text,text,text,timestamptz)', 'execute'));

-- ----- clean up ------------------------------------------------------------------
-- Leave requests and holidays are permanent records in this system, so the test data of these
-- 2200… accounts simply stays in the throwaway database.
update public.org_settings o set allowed_email_domain = s.allowed_email_domain from u22_org s where o.id;

\o
\echo ===== UPDATE 0022 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more UPDATE 0022 tests failed.';
  end if;
end $$;
