-- =====================================================================
-- UPDATE 0022 — AUTOMATED APPROVED-LEAVE SYNCHRONISATION WITH GOOGLE CALENDAR
-- Run this file ON ITS OWN, after 0021. Additive: no data is deleted or rewritten, and every
-- existing workflow (approval, cancellation, balances, timesheets, suggestions) is unchanged.
--
-- How it works
--   * leave_time_records (the authoritative approved-absence records, update 0006/0011) stay the
--     single source of truth. A trigger turns every change to them into a row in a durable outbox
--     (leave_calendar_events): one row per approved leave DAY, saying what the employee's calendar
--     should look like ('present' = an event must exist, 'absent' = it must be gone).
--   * The application worker claims due rows, calls Google, and reports the outcome back. Google is
--     never called inside the approval transaction, so a Calendar failure can never undo an approval.
--   * Only employees who switched the feature on AND granted the extra Google write permission get
--     events, and only for today and future days (approved history is never back-filled).
-- Rollback: supabase/rollback/0022_rollback.sql
-- =====================================================================
begin;

do $pre$
begin
  if to_regclass('public.calendar_connections') is null or to_regclass('public.leave_time_records') is null then
    raise exception 'UPDATE 0022 STOPPED — nothing was changed. Apply 0019 (Google Calendar) and the earlier leave updates first.';
  end if;
  if to_regclass('public.leave_calendar_events') is not null then
    raise exception 'UPDATE 0022 STOPPED — nothing was changed. 0022 has already been applied to this database.';
  end if;
  if to_regprocedure('public.get_employee_work_schedule(uuid,date)') is null
     or to_regprocedure('public.employee_session_minutes(public.work_schedule,text)') is null then
    raise exception 'UPDATE 0022 STOPPED — nothing was changed. The working-schedule functions are missing.';
  end if;
end $pre$;

-- ---------------------------------------------------------------------
-- 1. The employee's choice, and what Google actually granted
-- ---------------------------------------------------------------------
alter table public.calendar_connections
  add column leave_sync_enabled  boolean not null default false,
  add column leave_write_granted boolean not null default false,
  add column last_leave_sync_at  timestamptz;

comment on column public.calendar_connections.leave_sync_enabled is
  'The employee asked for approved leave to be blocked in their own Google Calendar.';
comment on column public.calendar_connections.leave_write_granted is
  'Google granted the extra permission to manage events on the employee''s own calendars.';

-- ---------------------------------------------------------------------
-- 2. The outbox: one row per approved leave day of one employee
-- ---------------------------------------------------------------------
create table public.leave_calendar_events (
  id               uuid primary key default gen_random_uuid(),
  user_id          uuid not null references public.profiles(id) on delete cascade,
  leave_request_id uuid not null references public.leave_requests(id) on delete cascade,
  work_date        date not null,
  leave_session    text not null check (leave_session in ('full', 'AM', 'PM')),
  all_day          boolean not null default true,
  -- minutes from midnight in the COMPANY time zone; null for an all-day event
  start_min        int check (start_min is null or start_min between 0 and 1440),
  end_min          int check (end_min   is null or end_min   between 0 and 1440),
  desired_state    text not null check (desired_state in ('present', 'absent')),
  sync_status      text not null default 'pending' check (sync_status in ('pending', 'working', 'synced', 'failed', 'orphaned')),
  google_event_id  text check (google_event_id is null or length(google_event_id) between 1 and 1024),
  attempts         int  not null default 0 check (attempts >= 0),
  last_error       text check (last_error is null or length(last_error) <= 60),   -- a CODE, never Google's text
  next_attempt_at  timestamptz,
  last_synced_at   timestamptz,
  locked_at        timestamptz,
  notified_at      timestamptz,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  constraint lce_one_per_leave_day unique (leave_request_id, work_date),
  constraint lce_times_chk check (
       (all_day and start_min is null and end_min is null)
    or (not all_day and start_min is not null and end_min is not null and end_min > start_min)),
  constraint lce_absent_chk check (desired_state = 'present' or sync_status <> 'synced' or google_event_id is null)
);
create index lce_due_idx  on public.leave_calendar_events(next_attempt_at) where sync_status in ('pending', 'working');
create index lce_user_idx on public.leave_calendar_events(user_id, work_date);
create index lce_leave_idx on public.leave_calendar_events(leave_request_id);

alter table public.leave_calendar_events enable row level security;
revoke all on public.leave_calendar_events from public, anon, authenticated;
-- The employee sees the sync state of THEIR OWN leave. Nobody else does: a manager never needs the
-- employee's calendar event ids, and never sees them here.
grant select on public.leave_calendar_events to authenticated;
grant select, insert, update, delete on public.leave_calendar_events to service_role;
create policy lce_own on public.leave_calendar_events for select to authenticated using (user_id = auth.uid());

-- Row changes only ever come from the functions below (service role) or the trigger.
create or replace function public.lce_touch() returns trigger language plpgsql set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;
create trigger lce_touch before update on public.leave_calendar_events
  for each row execute function public.lce_touch();

-- ---------------------------------------------------------------------
-- 3. What the calendar should show for one approved leave day
--    Times come from the employee's EFFECTIVE schedule (overrides, breaks) — never hard-coded.
-- ---------------------------------------------------------------------
create or replace function public.leave_calendar_window(p_user uuid, p_date date, p_session text)
returns table (all_day boolean, start_min int, end_min int)
language plpgsql stable security definer set search_path = '' as $$
declare s public.work_schedule;
begin
  if coalesce(p_session, 'full') = 'full' then
    return query select true, null::int, null::int;   -- a whole working day: an all-day busy event
    return;
  end if;
  s := public.get_employee_work_schedule(p_user, p_date);
  if p_session = 'AM' then
    return query select false, s.day_start_min, s.break_start_min;
  else
    return query select false, s.break_end_min, s.day_end_min;
  end if;
end $$;

-- ---------------------------------------------------------------------
-- 4. The trigger: every change to approved absence becomes a job
-- ---------------------------------------------------------------------
create or replace function public.leave_calendar_enqueue() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  enabled boolean;
  w       record;
  sess    text;
begin
  if new.status = 'active' then
    select c.leave_sync_enabled and c.leave_write_granted into enabled
      from public.calendar_connections c
     where c.user_id = new.user_id and c.provider = 'google_calendar';
    -- Not connected, switched off, or permission not granted: nothing is created. Events that already
    -- exist are left exactly as they are (switching off never deletes what is already in the calendar).
    if not coalesce(enabled, false) then return new; end if;
    -- Approved history is never back-filled into a calendar.
    if new.work_date < public.org_today() then return new; end if;

    sess := case when new.leave_session in ('AM', 'PM') then new.leave_session else 'full' end;
    select * into w from public.leave_calendar_window(new.user_id, new.work_date, sess);
    if not w.all_day and (w.start_min is null or w.end_min is null or w.end_min <= w.start_min) then
      return new;  -- a session with no scheduled minutes: nothing to block
    end if;

    insert into public.leave_calendar_events
      (user_id, leave_request_id, work_date, leave_session, all_day, start_min, end_min, desired_state, sync_status, next_attempt_at)
    values (new.user_id, new.leave_request_id, new.work_date, sess, w.all_day, w.start_min, w.end_min, 'present', 'pending', now())
    on conflict (leave_request_id, work_date) do update
      set leave_session   = excluded.leave_session,
          all_day         = excluded.all_day,
          start_min       = excluded.start_min,
          end_min         = excluded.end_min,
          desired_state   = 'present',
          -- already correct in Google and nothing changed: leave it alone (no duplicate work)
          sync_status     = case when public.leave_calendar_events.desired_state = 'present'
                                  and public.leave_calendar_events.sync_status = 'synced'
                                  and public.leave_calendar_events.all_day   is not distinct from excluded.all_day
                                  and public.leave_calendar_events.start_min is not distinct from excluded.start_min
                                  and public.leave_calendar_events.end_min   is not distinct from excluded.end_min
                                 then 'synced' else 'pending' end,
          attempts        = case when public.leave_calendar_events.sync_status = 'synced' then public.leave_calendar_events.attempts else 0 end,
          last_error      = null,
          next_attempt_at = now(),
          locked_at       = null;
  else
    -- Revoked (rejected, changed, cancelled, leave corrected): the event must go. Rows that never
    -- reached Google simply settle; rows with an event id are queued for deletion.
    update public.leave_calendar_events e
       set desired_state   = 'absent',
           sync_status     = case when e.google_event_id is null then 'synced' else 'pending' end,
           attempts        = 0,
           last_error      = null,
           next_attempt_at = now(),
           locked_at       = null
     where e.leave_request_id = new.leave_request_id and e.work_date = new.work_date
       and (e.desired_state <> 'absent' or e.sync_status in ('failed', 'working'));
  end if;
  return new;
end $$;

drop trigger if exists leave_time_records_calendar on public.leave_time_records;
create trigger leave_time_records_calendar after insert or update on public.leave_time_records
  for each row execute function public.leave_calendar_enqueue();

-- ---------------------------------------------------------------------
-- 5. Employee controls (their own connection only)
-- ---------------------------------------------------------------------

-- Queue every eligible upcoming approved leave day of one employee. Idempotent: a day that is
-- already correct in Google keeps its 'synced' state, so reconnecting never creates duplicates.
create or replace function public._leave_calendar_queue_upcoming(p_user uuid)
returns int language plpgsql security definer set search_path = '' as $$
declare r record; w record; n int := 0;
begin
  for r in
    select l.leave_request_id, l.work_date,
           case when l.leave_session in ('AM', 'PM') then l.leave_session else 'full' end as sess
      from public.leave_time_records l
      join public.leave_requests q on q.id = l.leave_request_id
     where l.user_id = p_user and l.status = 'active' and q.status = 'approved'
       and l.work_date >= public.org_today()
     order by l.work_date
     limit 400
  loop
    select * into w from public.leave_calendar_window(p_user, r.work_date, r.sess);
    if not w.all_day and (w.start_min is null or w.end_min is null or w.end_min <= w.start_min) then continue; end if;
    insert into public.leave_calendar_events
      (user_id, leave_request_id, work_date, leave_session, all_day, start_min, end_min, desired_state, sync_status, next_attempt_at)
    values (p_user, r.leave_request_id, r.work_date, r.sess, w.all_day, w.start_min, w.end_min, 'present', 'pending', now())
    on conflict (leave_request_id, work_date) do update
      set leave_session = excluded.leave_session, all_day = excluded.all_day,
          start_min = excluded.start_min, end_min = excluded.end_min, desired_state = 'present',
          sync_status = case when public.leave_calendar_events.desired_state = 'present'
                              and public.leave_calendar_events.sync_status = 'synced'
                              and public.leave_calendar_events.all_day   is not distinct from excluded.all_day
                              and public.leave_calendar_events.start_min is not distinct from excluded.start_min
                              and public.leave_calendar_events.end_min   is not distinct from excluded.end_min
                             then 'synced' else 'pending' end,
          attempts = 0, last_error = null, next_attempt_at = now(), locked_at = null;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Switch the feature on or off. Switching on needs the Google write permission to be granted already
-- (the app sends the employee to Google first); switching off never touches events already created.
create or replace function public.set_leave_calendar_sync(p_enabled boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); c public.calendar_connections; queued int := 0;
begin
  if uid is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  select * into c from public.calendar_connections where user_id = uid and provider = 'google_calendar' for update;
  if not found then raise exception 'LEAVE_SYNC_NOT_CONNECTED: Connect Google Calendar first.'; end if;
  if p_enabled and not c.leave_write_granted then
    raise exception 'LEAVE_SYNC_NEEDS_PERMISSION: Google has not given this app permission to add events to your calendar.';
  end if;
  update public.calendar_connections set leave_sync_enabled = p_enabled, updated_at = now() where id = c.id;
  if p_enabled then
    queued := public._leave_calendar_queue_upcoming(uid);
  else
    -- Nothing has been created for these yet, so they are simply dropped from the queue.
    delete from public.leave_calendar_events
     where user_id = uid and desired_state = 'present' and google_event_id is null and sync_status in ('pending', 'working', 'failed');
  end if;
  insert into public.audit_logs(actor_id, actor_name, action, detail)
  values (uid, (select full_name from public.profiles where id = uid),
          case when p_enabled then 'Leave calendar sync switched on' else 'Leave calendar sync switched off' end,
          case when p_enabled then format('%s upcoming approved leave day(s) queued for the employee''s own Google Calendar.', queued)
               else 'Approved leave will no longer be added to the employee''s Google Calendar.' end);
  return jsonb_build_object('enabled', p_enabled, 'queued', queued);
end $$;

-- "Remove the leave events this app put in my calendar" (today onwards). Used before disconnecting.
create or replace function public.leave_calendar_remove_future()
returns int language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); n int;
begin
  if uid is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  update public.leave_calendar_events
     set desired_state = 'absent', sync_status = 'pending', attempts = 0, last_error = null,
         next_attempt_at = now(), locked_at = null
   where user_id = uid and work_date >= public.org_today() and google_event_id is not null and sync_status <> 'orphaned';
  get diagnostics n = row_count;
  delete from public.leave_calendar_events
   where user_id = uid and work_date >= public.org_today() and google_event_id is null and desired_state = 'present';
  return n;
end $$;

-- Manual "Retry sync" for the employee's own failed days.
create or replace function public.leave_calendar_retry(p_leave uuid default null)
returns int language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); n int;
begin
  if uid is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_leave is not null and not exists (select 1 from public.leave_requests where id = p_leave and user_id = uid) then
    raise exception 'Leave request not found.';
  end if;
  update public.leave_calendar_events
     set sync_status = 'pending', attempts = 0, last_error = null, next_attempt_at = now(), locked_at = null, notified_at = null
   where user_id = uid and sync_status in ('failed', 'orphaned') and (p_leave is null or leave_request_id = p_leave);
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------------------------------------------------------------------
-- 6. Worker functions (service role only)
-- ---------------------------------------------------------------------

-- Claim due jobs. 'working' rows older than 10 minutes are treated as abandoned and retried, so an
-- interrupted run (deploy, crash, timeout) never leaves a day stuck.
create or replace function public.leave_calendar_claim(p_limit int default 25, p_user uuid default null)
returns table (
  id uuid, user_id uuid, leave_request_id uuid, work_date date, leave_session text,
  all_day boolean, start_min int, end_min int, desired_state text, google_event_id text,
  attempts int, leave_type text, connection_email text, time_zone text)
language plpgsql security definer set search_path = '' as $$
declare lim int := greatest(1, least(coalesce(p_limit, 25), 100));
begin
  return query
  with due as (
    select e.id
      from public.leave_calendar_events e
      join public.calendar_connections c on c.user_id = e.user_id and c.provider = 'google_calendar'
     where (p_user is null or e.user_id = p_user)
       and c.connection_status = 'active' and c.leave_write_granted
       -- an 'absent' job must still run when the employee switched the feature off
       and (e.desired_state = 'absent' or c.leave_sync_enabled)
       and (e.sync_status = 'pending' and coalesce(e.next_attempt_at, now()) <= now()
            or e.sync_status = 'working' and e.locked_at < now() - interval '10 minutes')
     order by coalesce(e.next_attempt_at, e.created_at)
     limit lim
     for update of e skip locked
  ), taken as (
    update public.leave_calendar_events e
       set sync_status = 'working', locked_at = now(), attempts = e.attempts + 1
      from due where e.id = due.id
    returning e.*
  )
  select t.id, t.user_id, t.leave_request_id, t.work_date, t.leave_session, t.all_day, t.start_min, t.end_min,
         t.desired_state, t.google_event_id, t.attempts,
         (select l.leave_type::text from public.leave_time_records l
           where l.leave_request_id = t.leave_request_id and l.work_date = t.work_date),
         (select c.connected_account_email from public.calendar_connections c
           where c.user_id = t.user_id and c.provider = 'google_calendar'),
         (select coalesce(nullif(o.timezone, ''), 'UTC') from public.org_settings o where o.id)
    from taken t;
end $$;

-- Record the outcome of one job. Retryable failures back off; permanent ones stop and the employee is
-- told once. The employee's leave record itself is never touched here.
create or replace function public.leave_calendar_complete(
  p_id uuid, p_ok boolean, p_event_id text default null, p_error text default null,
  p_retryable boolean default true, p_reconnect boolean default false)
returns text language plpgsql security definer set search_path = '' as $$
declare
  e public.leave_calendar_events;
  max_attempts constant int := 6;
  delay interval;
  new_status text;
  told boolean;
begin
  select * into e from public.leave_calendar_events where id = p_id for update;
  if not found then return 'gone'; end if;

  if p_ok then
    update public.leave_calendar_events
       set sync_status = 'synced',
           google_event_id = case when e.desired_state = 'present' then coalesce(nullif(btrim(coalesce(p_event_id, '')), ''), e.google_event_id) else null end,
           last_error = null, next_attempt_at = null, locked_at = null, last_synced_at = now(), notified_at = null
     where id = e.id;
    update public.calendar_connections set last_leave_sync_at = now(), updated_at = now()
     where user_id = e.user_id and provider = 'google_calendar';
    return 'synced';
  end if;

  if p_reconnect then
    perform public.calendar_connection_mark(e.user_id, 'google_calendar', 'revoked');
  end if;

  if p_retryable and e.attempts < max_attempts then
    delay := make_interval(secs => least(3600, 60 * power(2, greatest(0, e.attempts - 1))::int));
    update public.leave_calendar_events
       set sync_status = 'pending', last_error = left(coalesce(p_error, 'error'), 60),
           next_attempt_at = now() + delay, locked_at = null
     where id = e.id;
    return 'retry';
  end if;

  new_status := 'failed';
  update public.leave_calendar_events
     set sync_status = new_status, last_error = left(coalesce(p_error, 'error'), 60), next_attempt_at = null, locked_at = null
   where id = e.id;

  -- one message per leave request per day, never a stream of them
  select exists (select 1 from public.leave_calendar_events x
                  where x.leave_request_id = e.leave_request_id and x.notified_at > now() - interval '24 hours') into told;
  if not told then
    update public.leave_calendar_events set notified_at = now() where id = e.id;
    perform public._notify(e.user_id, 'info',
      case when p_reconnect
           then format('Your approved leave on %s could not be added to Google Calendar: the Google connection has expired. Reconnect Google Calendar in My Profile to retry.', e.work_date)
           else format('Your approved leave on %s could not be added to Google Calendar. Open My Leave to retry.', e.work_date) end,
      case when p_reconnect then '/profile' else '/leave?tab=history' end);
  end if;
  return new_status;
end $$;

-- Google says the write permission is (not) granted — recorded when the employee returns from Google.
create or replace function public.calendar_leave_write_set(p_user uuid, p_provider text, p_granted boolean, p_enable boolean default false)
returns boolean language plpgsql security definer set search_path = '' as $$
declare cid uuid; queued int := 0;
begin
  if p_provider <> 'google_calendar' then raise exception 'Unknown integration.'; end if;
  select id into cid from public.calendar_connections where user_id = p_user and provider = p_provider for update;
  if cid is null then return false; end if;
  update public.calendar_connections
     set leave_write_granted = p_granted,
         leave_sync_enabled  = case when p_granted and p_enable then true
                                    when not p_granted then leave_sync_enabled   -- the choice is kept; it simply cannot run
                                    else leave_sync_enabled end,
         updated_at = now()
   where id = cid;
  if p_granted and p_enable then
    queued := public._leave_calendar_queue_upcoming(p_user);
    insert into public.audit_logs(actor_id, actor_name, action, detail)
    values (p_user, (select full_name from public.profiles where id = p_user), 'Leave calendar sync switched on',
            format('Permission granted on Google; %s upcoming approved leave day(s) queued.', queued));
  end if;
  return true;
end $$;

-- ---------------------------------------------------------------------
-- 7. Disconnecting: credentials go, and the employee is told what stays in their calendar
-- ---------------------------------------------------------------------
create or replace function public.calendar_connection_remove(p_user uuid, p_provider text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare n int; left_behind int := 0;
begin
  delete from public.timesheet_suggestions where user_id = p_user and provider = p_provider and status <> 'accepted';
  if p_provider = 'google_calendar' then
    -- nothing reached Google for these: drop them
    delete from public.leave_calendar_events where user_id = p_user and google_event_id is null;
    -- these ARE in the person's calendar and can no longer be removed by this app
    update public.leave_calendar_events
       set sync_status = 'orphaned', last_error = 'disconnected', next_attempt_at = null, locked_at = null
     where user_id = p_user and google_event_id is not null and work_date >= public.org_today();
    get diagnostics left_behind = row_count;
  end if;
  delete from public.calendar_connections where user_id = p_user and provider = p_provider;
  get diagnostics n = row_count;
  delete from public.calendar_oauth_transactions where user_id = p_user and provider = p_provider;
  if n > 0 then
    insert into public.audit_logs(actor_id, actor_name, action, detail)
    values (p_user, (select full_name from public.profiles where id = p_user),
            case when p_provider = 'google_calendar' then 'Google Calendar disconnected' else 'Integration disconnected' end,
            case when p_provider = 'google_calendar'
                 then format('Stored calendar credentials were deleted. Timesheet entries were kept. %s upcoming leave event(s) remain in the employee''s own Google Calendar.', left_behind)
                 else 'Stored credentials were deleted.' end);
  end if;
  return n > 0;
end $$;

-- ---------------------------------------------------------------------
-- 8. Privileges
-- ---------------------------------------------------------------------
revoke all on function public.leave_calendar_window(uuid, date, text), public._leave_calendar_queue_upcoming(uuid) from public, anon, authenticated;
revoke all on function public.set_leave_calendar_sync(boolean), public.leave_calendar_remove_future(), public.leave_calendar_retry(uuid) from public, anon;
grant execute on function public.set_leave_calendar_sync(boolean), public.leave_calendar_remove_future(), public.leave_calendar_retry(uuid) to authenticated;

revoke all on function
  public.leave_calendar_claim(int, uuid),
  public.leave_calendar_complete(uuid, boolean, text, text, boolean, boolean),
  public.calendar_leave_write_set(uuid, text, boolean, boolean)
from public, anon, authenticated;
grant execute on function
  public.leave_calendar_claim(int, uuid),
  public.leave_calendar_complete(uuid, boolean, text, text, boolean, boolean),
  public.calendar_leave_write_set(uuid, text, boolean, boolean),
  public.leave_calendar_window(uuid, date, text),
  public._leave_calendar_queue_upcoming(uuid)
to service_role;

insert into public.audit_logs(actor_name, action, detail)
values ('Database operator', 'Update 0022 applied',
        'Approved leave can now be synchronised to each employee''s own Google Calendar (opt-in, outbox-based).');

commit;
