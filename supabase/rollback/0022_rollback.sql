-- =====================================================================
-- Rollback for 0022 — removes approved-leave synchronisation with Google Calendar.
-- STOPS, changing nothing, if 0022 is not applied.
--
--   * The queue table is KEPT as leave_calendar_events_0022_saved (locked: row level security on,
--     no policy, no application privileges), because it holds the Google event ids of events that
--     are still in people's calendars. Check it, remove those events, then drop it yourself.
--     This script never drops it.
--   * Approved leave, absence records (leave_time_records), balances, timesheets, Google Calendar
--     connections, stored credentials and timesheet suggestions are NOT touched. 0019, 0020 and 0021
--     keep working exactly as before.
--   * Events this app already created STAY in the employees' calendars: after this rollback the app
--     can no longer remove them. Tell the affected people, or run "Remove my leave events" first.
--
-- Deploy the previous app build FIRST (or at the same time): the 0022 build reads these columns.
-- =====================================================================
begin;
do $pre$
begin
  if to_regclass('public.leave_calendar_events') is null then
    raise exception '0022 ROLLBACK STOPPED — nothing was changed. 0022 is not applied.';
  end if;
end $pre$;

drop trigger if exists leave_time_records_calendar on public.leave_time_records;
drop function if exists public.leave_calendar_enqueue();
drop function if exists public.leave_calendar_claim(int, uuid);
drop function if exists public.leave_calendar_complete(uuid, boolean, text, text, boolean, boolean);
drop function if exists public.calendar_leave_write_set(uuid, text, boolean, boolean);
drop function if exists public.set_leave_calendar_sync(boolean);
drop function if exists public.leave_calendar_remove_future();
drop function if exists public.leave_calendar_retry(uuid);
drop function if exists public._leave_calendar_queue_upcoming(uuid);
drop function if exists public.leave_calendar_window(uuid, date, text);

-- the Google event ids are evidence of what is still in people's calendars: keep them aside
drop table if exists public.leave_calendar_events_0022_saved;
create table public.leave_calendar_events_0022_saved as select * from public.leave_calendar_events;
alter table public.leave_calendar_events_0022_saved enable row level security;
revoke all on public.leave_calendar_events_0022_saved from public, anon, authenticated;

drop trigger if exists lce_touch on public.leave_calendar_events;
drop table public.leave_calendar_events;
drop function if exists public.lce_touch();

alter table public.calendar_connections
  drop column leave_sync_enabled,
  drop column leave_write_granted,
  drop column last_leave_sync_at;

-- back to the 0020 version (no leave-calendar clean-up on disconnect)
create or replace function public.calendar_connection_remove(p_user uuid, p_provider text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  delete from public.timesheet_suggestions where user_id = p_user and provider = p_provider and status <> 'accepted';
  delete from public.calendar_connections where user_id = p_user and provider = p_provider;
  get diagnostics n = row_count;
  delete from public.calendar_oauth_transactions where user_id = p_user and provider = p_provider;
  if n > 0 then
    insert into public.audit_logs(actor_id, actor_name, action, detail)
    values (p_user, (select full_name from public.profiles where id = p_user),
            case when p_provider = 'google_calendar' then 'Google Calendar disconnected' else 'Integration disconnected' end,
            'Stored credentials were deleted. Timesheet entries were kept.');
  end if;
  return n > 0;
end $$;

insert into public.audit_logs(actor_name, action, detail)
values ('Database operator', 'Update 0022 rolled back',
        'Approved-leave calendar synchronisation removed. Event ids kept in leave_calendar_events_0022_saved; events already created remain in employees'' calendars.');

commit;
