-- UPDATE 0024 — Refresh existing Google half-day events after schedule changes (STLA-M070).
-- Apply after 0023. Only the calendar outbox is reconciled. Approved leave requests,
-- leave_consumption and leave_time_records are never recalculated or written here.
begin;
do $pre$
begin
  if to_regclass('public.leave_calendar_events') is null then
    raise exception 'UPDATE 0024 STOPPED — apply 0022 and 0023 first.';
  end if;
  if exists (select 1 from information_schema.columns where table_schema = 'public'
             and table_name = 'leave_calendar_events' and column_name = 'schedule_refresh_pending') then
    raise exception 'UPDATE 0024 STOPPED — this update has already been applied.';
  end if;
end $pre$;

-- Keep ownership of a claimed job until the worker returns. Changing its window must
-- not allow another worker to race the old PATCH or let the old completion mark it synced.
alter table public.leave_calendar_events
  add column schedule_refresh_pending boolean not null default false;

-- Reconcile EXISTING desired-present half-days, never backfill or resurrect deletions.
-- No row limit: a later half-day must not be starved behind the first 400 approved days.
create or replace function public._leave_calendar_refresh_schedule(p_user uuid, p_from date)
returns integer language plpgsql security definer set search_path = '' as $$
declare e record; w record; invalid boolean; n integer := 0;
begin
  for e in
    select ce.*
      from public.leave_calendar_events ce
      join public.leave_time_records l on l.leave_request_id = ce.leave_request_id
                                     and l.work_date = ce.work_date and l.user_id = ce.user_id
      join public.leave_requests q on q.id = ce.leave_request_id and q.user_id = ce.user_id
      join public.calendar_connections c on c.user_id = ce.user_id and c.provider = 'google_calendar'
      cross join lateral public.leave_calendar_window(ce.user_id, ce.work_date, ce.leave_session) win
     where (p_user is null or ce.user_id = p_user)
       and ce.work_date >= greatest(coalesce(p_from, public.org_today()), public.org_today())
       and ce.desired_state = 'present' and ce.leave_session in ('AM', 'PM')
       and l.status = 'active' and q.status = 'approved'
       and c.leave_sync_enabled and c.leave_write_granted and c.connection_status = 'active'
       -- Do not lock already-correct jobs: preserve the worker's SKIP LOCKED behaviour.
       and ((ce.all_day, ce.start_min, ce.end_min) is distinct from (win.all_day, win.start_min, win.end_min)
            or ce.last_error = 'schedule_session_empty')
     order by ce.id
     for update of ce
  loop
    select * into w from public.leave_calendar_window(e.user_id, e.work_date, e.leave_session);
    invalid := w.start_min is null or w.end_min is null or w.end_min <= w.start_min;
    if invalid then
      -- Keep the old event for review rather than silently removing approved leave.
      if e.last_error is not distinct from 'schedule_session_empty' then continue; end if;
      update public.leave_calendar_events
         set sync_status = case when e.sync_status = 'working' then 'working' else 'failed' end,
             schedule_refresh_pending = e.sync_status = 'working',
             last_error = 'schedule_session_empty', next_attempt_at = null,
             locked_at = case when e.sync_status = 'working' then e.locked_at else null end
       where id = e.id;
    elsif e.all_day is distinct from w.all_day
       or e.start_min is distinct from w.start_min or e.end_min is distinct from w.end_min
       or e.last_error = 'schedule_session_empty' then
      update public.leave_calendar_events
         set all_day = w.all_day, start_min = w.start_min, end_min = w.end_min,
             sync_status = case when e.sync_status = 'working' then 'working' else 'pending' end,
             schedule_refresh_pending = e.sync_status = 'working',
             attempts = case when e.sync_status = 'working' then e.attempts else 0 end,
             last_error = null, notified_at = null, next_attempt_at = now(),
             locked_at = case when e.sync_status = 'working' then e.locked_at else null end
       where id = e.id;
    else
      continue;
    end if;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function public._leave_calendar_refresh_schedule(uuid, date) from public, anon, authenticated;
grant execute on function public._leave_calendar_refresh_schedule(uuid, date) to service_role;

-- The actual schedule tables are the source of changes, including restoration by DELETE.
-- Resolve the effective schedule on EACH leave date so later overrides still take precedence.
create or replace function public.leave_calendar_schedule_changed()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_table_name = 'org_settings' then
    perform public._leave_calendar_refresh_schedule(null, public.org_today());
  elsif tg_op = 'DELETE' then
    perform public._leave_calendar_refresh_schedule(old.user_id, old.effective_from);
  elsif tg_op = 'INSERT' then
    perform public._leave_calendar_refresh_schedule(new.user_id, new.effective_from);
  else
    perform public._leave_calendar_refresh_schedule(old.user_id, old.effective_from);
    if new.user_id is distinct from old.user_id or new.effective_from is distinct from old.effective_from then
      perform public._leave_calendar_refresh_schedule(new.user_id, new.effective_from);
    end if;
  end if;
  return null;
end $$;
revoke all on function public.leave_calendar_schedule_changed() from public, anon, authenticated;

create trigger employee_schedule_calendar_refresh
  after insert or update or delete on public.employee_work_schedules
  for each row execute function public.leave_calendar_schedule_changed();
create trigger org_schedule_calendar_refresh
  after update of work_days, day_start_min, break_start_min, break_end_min, day_end_min on public.org_settings
  for each row when ((old.work_days, old.day_start_min, old.break_start_min, old.break_end_min, old.day_end_min)
                 is distinct from
                    (new.work_days, new.day_start_min, new.break_start_min, new.break_end_min, new.day_end_min))
  execute function public.leave_calendar_schedule_changed();

create or replace function public.leave_calendar_claim(p_limit int default 25, p_user uuid default null)
returns table (
  id uuid, user_id uuid, leave_request_id uuid, work_date date, leave_session text,
  all_day boolean, start_min int, end_min int, desired_state text, google_event_id text,
  attempts int, leave_type text, connection_email text, time_zone text)
language plpgsql security definer set search_path = '' as $$
declare lim int := greatest(1, least(coalesce(p_limit, 25), 100));
begin
  -- Repair already-stale rows and re-check invalid sessions after a manual retry.
  perform public._leave_calendar_refresh_schedule(p_user, public.org_today());
  return query
  with due as (
    select e.id
      from public.leave_calendar_events e
      join public.calendar_connections c on c.user_id = e.user_id and c.provider = 'google_calendar'
     where (p_user is null or e.user_id = p_user)
       and c.connection_status = 'active' and c.leave_write_granted
       -- an 'absent' job must still run when the employee switched the feature off
       and (e.desired_state = 'absent' or c.leave_sync_enabled)
       and (e.desired_state = 'absent' or e.last_error is distinct from 'schedule_session_empty')
       and (e.sync_status = 'pending' and coalesce(e.next_attempt_at, now()) <= now()
            or e.sync_status = 'working' and e.locked_at < now() - interval '10 minutes')
     order by coalesce(e.next_attempt_at, e.created_at)
     limit lim
     for update of e skip locked
  ), taken as (
    update public.leave_calendar_events e
       set sync_status = 'working', locked_at = now(), attempts = e.attempts + 1,
           schedule_refresh_pending = false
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
       set sync_status = case when e.schedule_refresh_pending
                                  then case when e.last_error = 'schedule_session_empty' then 'failed' else 'pending' end
                                  else 'synced' end,
           google_event_id = case when e.desired_state = 'present' then coalesce(nullif(btrim(coalesce(p_event_id, '')), ''), e.google_event_id) else null end,
           last_error = case when e.schedule_refresh_pending and e.last_error = 'schedule_session_empty'
                             then e.last_error else null end,
           next_attempt_at = case when e.schedule_refresh_pending and e.last_error is distinct from 'schedule_session_empty'
                                  then now() else null end,
           attempts = case when e.schedule_refresh_pending then 0 else e.attempts end,
           schedule_refresh_pending = false,
           locked_at = null, last_synced_at = now(), notified_at = null
     where id = e.id;
    update public.calendar_connections set last_leave_sync_at = now(), updated_at = now()
     where user_id = e.user_id and provider = 'google_calendar';
    -- A successful write of the OLD window is not a successful sync of the NEW one.
    if e.schedule_refresh_pending then
      return case when e.last_error = 'schedule_session_empty' then 'failed' else 'retry' end;
    end if;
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

-- Repair future half-days left stale by schedule changes made before this update.
select public._leave_calendar_refresh_schedule(null, public.org_today());
commit;
