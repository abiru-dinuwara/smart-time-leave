-- =====================================================================
-- 0006 — Five-day timesheet submission window (automatic freeze),
--        approved-leave / non-working-day exemptions, approver-granted
--        correction windows, employee "My Active Projects", and
--        project read access limited to people who work with the project.
--
-- Run AFTER 0001 … 0005, once, in Supabase: SQL Editor -> New query ->
-- paste -> Run. The whole file runs in one transaction: it either all
-- applies or nothing changes.
--
-- Safe for a live database:
--   * no tables are dropped and no rows are deleted
--   * new columns have defaults; existing rows keep their status
--   * functions are replaced in place (CREATE OR REPLACE)
--   * the one-timesheet-per-day constraint (daily_timesheets_one_per_day,
--     migration 0003) is kept exactly as it is
--
-- THE FIVE-DAY RULE (org_settings.ts_submit_window_days, default 5)
--   For work date D the employee may add, edit, delete and submit entries
--   from D up to and including D + 4 (calendar days, company time zone).
--   From the start of D + 5 (00:00 company time) the day is FROZEN.
--     10 Dec -> last day 14 Dec -> frozen from 15 Dec 00:00
--   The database clock decides (now(), org_settings.timezone). No scheduled
--   job is needed: every write checks the deadline at the moment it happens.
--
--   Earliest deadline wins:
--     not submitted / changes requested -> until the deadline
--     submitted                         -> 30 minutes after (re)submission,
--                                          only while not reviewed, and never
--                                          after the deadline
--     approved / rejected               -> never
--
--   Controlled exception: only the employee's approver (same routing as
--   approvals) can give a frozen day a correction window:
--     * "Request changes" opens a correction window of
--       org_settings.ts_correction_window_days (default 2) days
--     * reopen_timesheet_day() reopens a frozen unsubmitted / missing day
--   Both are written to the timesheet history and the audit log.
--   Employees can never reopen their own timesheets.
--
-- NOT REQUIRED (never "missing" or "frozen" as a violation):
--   * dates covered by APPROVED full-day leave (pending/draft leave does not count)
--   * company holidays
--   * weekdays that are not in org_settings.working_weekdays (default Mon–Fri)
--   Half-day approved leave: the timesheet is still required, for half the
--   normal daily hours.
-- =====================================================================

begin;

-- =====================================================================
-- 1. Settings
-- =====================================================================
alter table public.org_settings add column if not exists ts_submit_window_days     int      not null default 5;
alter table public.org_settings add column if not exists ts_correction_window_days int      not null default 2;
alter table public.org_settings add column if not exists working_weekdays          smallint[] not null default '{1,2,3,4,5}';

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'org_settings_ts_window_chk') then
    alter table public.org_settings add constraint org_settings_ts_window_chk
      check (ts_submit_window_days between 1 and 31);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'org_settings_ts_correction_chk') then
    alter table public.org_settings add constraint org_settings_ts_correction_chk
      check (ts_correction_window_days between 1 and 14);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'org_settings_working_weekdays_chk') then
    alter table public.org_settings add constraint org_settings_working_weekdays_chk
      check (cardinality(working_weekdays) between 1 and 7
             and working_weekdays <@ '{1,2,3,4,5,6,7}'::smallint[]);
  end if;
end $$;

-- End of an approver-granted correction window (NULL = none).
alter table public.daily_timesheets add column if not exists correction_until timestamptz;

-- =====================================================================
-- 2. Calendar helpers
-- =====================================================================

-- The company time zone, falling back to UTC if the setting is not a valid zone name.
create or replace function public.org_tz() returns text
language plpgsql stable security definer set search_path = '' as $$
declare tz text;
begin
  select nullif(btrim(timezone), '') into tz from public.org_settings;
  perform now() at time zone coalesce(tz, 'UTC');
  return coalesce(tz, 'UTC');
exception when others then
  return 'UTC';
end $$;

-- Moment the timesheet for p_date freezes: 00:00 (company time) on p_date + window days.
create or replace function public.timesheet_deadline(p_date date) returns timestamptz
language plpgsql stable security definer set search_path = '' as $$
declare n int;
begin
  select ts_submit_window_days into n from public.org_settings;
  return ((p_date + coalesce(n, 5))::timestamp at time zone public.org_tz());
end $$;

-- Working weekday (org_settings.working_weekdays, ISO 1 = Monday) and not a company holiday.
create or replace function public.is_working_day(p_date date) returns boolean
language sql stable security definer set search_path = '' as $$
  select extract(isodow from p_date)::smallint = any (coalesce((select working_weekdays from public.org_settings), '{1,2,3,4,5}'))
     and not exists (select 1 from public.holidays h where h.holiday_date = p_date)
$$;

-- Leave day counts follow the same configurable working week (default Mon–Fri: unchanged).
create or replace function public.working_days(p_start date, p_end date) returns int
language plpgsql stable set search_path = '' as $$
declare wd smallint[];
begin
  if p_end < p_start then return 0; end if;
  if p_end - p_start > 400 then raise exception 'Leave period is too long.'; end if;
  select coalesce(working_weekdays, '{1,2,3,4,5}') into wd from public.org_settings;
  return (select count(*)::int
          from generate_series(p_start::timestamp, p_end::timestamp, interval '1 day') g
          where extract(isodow from g)::smallint = any (coalesce(wd, '{1,2,3,4,5}'))
            and not exists (select 1 from public.holidays h where h.holiday_date = g::date));
end $$;

-- =====================================================================
-- 3. One rule for "may the owner change this day right now?"
--    NULL = allowed; otherwise the reason, shown to the employee as is.
--    Used by timesheet_day_editable (RLS), the entry trigger and
--    submit_timesheet_day, so the rule cannot drift apart.
-- =====================================================================
create or replace function public._ts_lock_reason(p_user uuid, p_date date) returns text
language plpgsql stable security definer set search_path = '' as $$
declare
  s    public.daily_timesheets;
  tz   text := public.org_tz();
  win  int;
  dl   timestamptz;
  eff  timestamptz;
  msg  text;
begin
  if p_date is null then return 'A work date is required.'; end if;
  if not exists (select 1 from public.profiles where id = p_user and active and tracks_time) then
    return 'Time tracking is not switched on for your account.';
  end if;
  if p_date > public.org_today() then
    return format('Time cannot be logged for a future date (%s).', to_char(p_date, 'DD Mon YYYY'));
  end if;

  select coalesce(ts_submit_window_days, 5) into win from public.org_settings;
  select * into s from public.daily_timesheets where user_id = p_user and work_date = p_date;
  dl  := public.timesheet_deadline(p_date);
  eff := greatest(dl, coalesce(s.correction_until, '-infinity'::timestamptz));

  if s.correction_until is not null and s.correction_until > dl then
    msg := format('The timesheet for %s is frozen: the correction period your approver allowed ended at %s (%s).',
                  to_char(p_date, 'FMDay DD Mon YYYY'), to_char(eff at time zone tz, 'DD Mon YYYY HH24:MI'), tz);
  else
    msg := format('The timesheet for %s is frozen: the %s-day submission window ended at %s (%s). Only your approver can reopen it.',
                  to_char(p_date, 'FMDay DD Mon YYYY'), win, to_char(eff at time zone tz, 'DD Mon YYYY HH24:MI'), tz);
  end if;

  if s.id is null or s.status in ('draft', 'changes') then
    if now() >= eff then return msg; end if;
    return null;
  elsif s.status = 'submitted' then
    if s.reviewed_at is not null then
      return 'This timesheet has already been reviewed, so it can no longer be edited.';
    end if;
    if now() >= eff then return msg; end if;
    if s.edit_until is null or now() >= s.edit_until then
      return 'The 30-minute editing period for this timesheet has ended.';
    end if;
    return null;
  end if;
  return 'This timesheet has already been reviewed and can no longer be changed.';
end $$;

-- Same signature as 0003 (used by RLS on time_entries and by the app).
create or replace function public.timesheet_day_editable(p_user uuid, p_date date) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(p_user = auth.uid() and public.is_member()
                  and public._ts_lock_reason(p_user, p_date) is null, false)
$$;

-- =====================================================================
-- 4. Entry trigger: same field rules as 0005, five-day lock added
-- =====================================================================
create or replace function public.time_entry_daily_rules() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  s      public.daily_timesheets;
  today  date := public.org_today();
  others int;
  why    text;
begin
  if public._ts_internal() or auth.uid() is null then
    return coalesce(new, old);
  end if;

  if tg_op = 'DELETE' then
    if old.user_id is distinct from auth.uid() then raise exception 'Not allowed.'; end if;
    -- lock the day first so a concurrent submit / delete is serialised
    select * into s from public.daily_timesheets
     where user_id = old.user_id and work_date = old.work_date for update;
    why := public._ts_lock_reason(old.user_id, old.work_date);
    if why is not null then raise exception '%', why; end if;
    if s.id is not null and s.status = 'submitted' then
      select count(*) into others from public.time_entries
       where user_id = old.user_id and work_date = old.work_date and id <> old.id;
      if others = 0 then
        raise exception 'A submitted timesheet must keep at least one entry. Edit the entry instead of deleting it.';
      end if;
    end if;
    return old;
  end if;

  if new.work_date is null then new.work_date := today; end if;
  if new.user_id is distinct from auth.uid() then raise exception 'Not allowed.'; end if;
  if tg_op = 'UPDATE' and (new.user_id <> old.user_id or new.work_date <> old.work_date) then
    raise exception 'The date of a time entry cannot be changed.';
  end if;

  if new.project_id is null then raise exception 'Project is required.'; end if;
  if new.start_time is null or new.end_time is null then
    raise exception 'Start time and end time are required.';
  end if;
  if coalesce(btrim(new.task), '') = '' then raise exception 'Task is required.'; end if;
  if coalesce(btrim(new.description), '') = '' then raise exception 'Work description is required.'; end if;
  if new.break_min is null or new.break_min < 0 then raise exception 'Break must be 0 minutes or more.'; end if;

  if (tg_op = 'INSERT' or new.project_id is distinct from old.project_id)
     and not public._can_log_to_project(new.user_id, new.project_id) then
    raise exception 'You are not assigned to this project (or it is archived). Ask the project manager to add you to the project team.';
  end if;

  -- Lock the day (if it exists) before checking, then check the five-day /
  -- 30-minute / review rules against the database clock.
  select * into s from public.daily_timesheets
   where user_id = new.user_id and work_date = new.work_date for update;
  why := public._ts_lock_reason(new.user_id, new.work_date);
  if why is not null then raise exception '%', why; end if;

  if s.id is null then
    -- ONE daily timesheet per user and date: the unique constraint makes a
    -- concurrent second insert wait and then do nothing.
    insert into public.daily_timesheets(user_id, work_date) values (new.user_id, new.work_date)
      on conflict (user_id, work_date) do nothing;
    select * into s from public.daily_timesheets
     where user_id = new.user_id and work_date = new.work_date for update;
  end if;

  new.status := case s.status when 'draft' then 'draft' when 'changes' then 'changes' else 'submitted' end::public.entry_status;
  new.submitted_at := case when s.status = 'submitted' then s.submitted_at
                           when tg_op = 'UPDATE' then old.submitted_at else null end;
  if tg_op = 'UPDATE' then new.review_note := old.review_note; else new.review_note := null; end if;
  return new;
end $$;

-- =====================================================================
-- 5. Submit (once per day; any date inside the window)
-- =====================================================================
create or replace function public.submit_timesheet_day(p_date date default null) returns int
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  d     date := coalesce(p_date, public.org_today());
  s     public.daily_timesheets;
  n     int;
  who   text;
  role_ public.app_role;
  route text;
  resub boolean;
  why   text;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not exists (select 1 from public.profiles where id = me and tracks_time) then
    raise exception 'Time tracking is not switched on for your account.';
  end if;
  if d > public.org_today() then raise exception 'A timesheet cannot be submitted for a future date.'; end if;

  -- Row lock: a double click, a second tab or a parallel request waits here,
  -- then sees status 'submitted' and is refused.
  select * into s from public.daily_timesheets where user_id = me and work_date = d for update;
  if not found then
    why := public._ts_lock_reason(me, d);
    if why is not null then raise exception '%', why; end if;
    raise exception 'There are no entries to submit for %.', d;
  end if;

  if s.status = 'submitted' then
    raise exception 'The timesheet for % has already been submitted. Each day can only be submitted once.', d;
  elsif s.status not in ('draft', 'changes') then
    raise exception 'The timesheet for % has already been reviewed.', d;
  end if;
  why := public._ts_lock_reason(me, d);
  if why is not null then raise exception '%', why; end if;
  resub := s.status = 'changes';

  select count(*) into n from public.time_entries where user_id = me and work_date = d;
  if n = 0 then raise exception 'Add at least one entry before submitting.'; end if;
  if exists (select 1 from public.time_entries
             where user_id = me and work_date = d
               and (coalesce(btrim(task), '') = '' or coalesce(btrim(description), '') = '')) then
    raise exception 'Every entry needs a task and a work description before the timesheet can be submitted.';
  end if;

  route := public._approval_route(me);
  perform public._require_approver(me, route);

  perform set_config('app.ts_internal', 'on', true);
  update public.daily_timesheets
     set status            = 'submitted',
         approval_route    = route,
         submitted_at      = coalesce(submitted_at, now()),
         last_submitted_at = now(),
         edit_until        = now() + interval '30 minutes',
         resubmissions     = resubmissions + case when resub then 1 else 0 end,
         reviewed_by = null, reviewed_at = null, review_note = null,
         updated_at        = now()
   where id = s.id;
  update public.time_entries
     set status = 'submitted', submitted_at = coalesce(submitted_at, now()), review_note = null
   where user_id = me and work_date = d and status in ('draft', 'changes', 'rejected');
  perform set_config('app.ts_internal', 'off', true);

  perform public._log_timesheet(s.id, me, d, case when resub then 'Resubmitted' else 'Submitted' end, s.status::text, 'submitted');

  select full_name, role into who, role_ from public.profiles where id = me;
  perform public._notify_route(me, route, 'approval',
    format('%s%s %s a timesheet for %s.', who,
           case when route = 'hr' then format(' (%s)', initcap(case role_ when 'pm' then 'project manager' else role_::text end)) else '' end,
           case when resub then 'resubmitted' else 'submitted' end, d),
    '/approvals?tab=timesheets');
  perform public._audit(case when resub then 'Timesheet resubmitted' else 'Timesheet submitted' end,
                        format('%s — %s (%s entries, to %s)', who, d, n, case route when 'hr' then 'HR' else 'line manager' end));
  return n;
end $$;

-- =====================================================================
-- 6. Decide: unchanged rules; "changes" now opens a correction window
-- =====================================================================
create or replace function public.decide_timesheet_day(p_user uuid, p_date date, p_decision text, p_note text default '')
returns void
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  s     public.daily_timesheets;
  route text;
  actor text;
  emp   text;
  label text;
  note  text := nullif(btrim(coalesce(p_note, '')), '');
  cwin  int;
  corr  timestamptz;
  tz    text := public.org_tz();
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_decision not in ('approved', 'rejected', 'changes') then raise exception 'Invalid decision.'; end if;
  if p_user = me then raise exception 'You cannot review your own timesheet.'; end if;

  select * into s from public.daily_timesheets where user_id = p_user and work_date = p_date for update;
  if not found or s.status <> 'submitted' then
    raise exception 'Nothing is waiting for review for this day.';
  end if;
  route := coalesce(s.approval_route, public._approval_route(p_user));
  if not public.can_decide_request(p_user, route) then
    if route = 'hr' then
      raise exception 'Timesheets from managers, project managers and leadership are reviewed by HR.';
    end if;
    raise exception 'Only the employee''s line manager can review this timesheet.';
  end if;
  if p_decision <> 'approved' and note is null then
    raise exception 'Please add a note so the employee knows what to fix.';
  end if;

  if p_decision = 'changes' then
    select coalesce(ts_correction_window_days, 2) into cwin from public.org_settings;
    corr := now() + make_interval(days => cwin);
  end if;

  perform set_config('app.ts_internal', 'on', true);
  update public.daily_timesheets
     set status = p_decision::public.entry_status, reviewed_by = me, reviewed_at = now(),
         review_note = note, updated_at = now(),
         correction_until = case when p_decision = 'changes' then corr else correction_until end
   where id = s.id;
  update public.time_entries
     set status = p_decision::public.entry_status, review_note = note
   where user_id = p_user and work_date = p_date and status = 'submitted';
  perform set_config('app.ts_internal', 'off', true);

  label := case p_decision when 'approved' then 'Approved' when 'rejected' then 'Rejected' else 'Changes requested' end;
  perform public._log_timesheet(s.id, p_user, p_date, label, 'submitted', p_decision, coalesce(note, ''));

  select full_name into actor from public.profiles where id = me;
  select full_name into emp   from public.profiles where id = p_user;

  -- Recorded exception: the correction window reaches past the normal deadline.
  if p_decision = 'changes' and corr > public.timesheet_deadline(p_date) then
    perform public._log_timesheet(s.id, p_user, p_date, 'Correction window granted', 'changes', 'changes',
      format('Open until %s (%s), after the normal submission deadline.', to_char(corr at time zone tz, 'DD Mon YYYY HH24:MI'), tz));
    perform public._audit('Timesheet correction window granted',
      format('%s — %s, until %s', emp, p_date, to_char(corr at time zone tz, 'DD Mon YYYY HH24:MI')));
  end if;

  perform public._notify(p_user,
    case p_decision when 'approved' then 'ts_approved' else 'changes' end,
    format('%s%s %s your timesheet for %s.%s%s', actor, case when route = 'hr' then ' (HR)' else '' end,
           case p_decision when 'approved' then 'approved' when 'rejected' then 'rejected' else 'requested changes on' end,
           p_date, case when note is null then '' else ' "' || note || '"' end,
           case when p_decision = 'changes'
                then format(' You can correct it until %s.',
                            to_char(greatest(corr, public.timesheet_deadline(p_date)) at time zone tz, 'DD Mon HH24:MI'))
                else '' end),
    case when p_decision = 'changes' then '/timesheet?date=' || p_date else '/timesheet?tab=history' end);
  perform public._audit('Timesheet ' || lower(label), format('%s — %s', emp, p_date));
end $$;

-- =====================================================================
-- 7. Approver-only: reopen a FROZEN day that was never submitted
--    (or whose correction window ran out). Recorded and notified.
-- =====================================================================
create or replace function public.reopen_timesheet_day(p_user uuid, p_date date, p_note text) returns timestamptz
language plpgsql security definer set search_path = '' as $$
declare
  me     uuid := auth.uid();
  s      public.daily_timesheets;
  route  text;
  note   text := nullif(btrim(coalesce(p_note, '')), '');
  cwin   int;
  until_ timestamptz;
  tz     text := public.org_tz();
  emp    text;
  actor  text;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_user is null or p_date is null then raise exception 'Choose the person and the day to reopen.'; end if;
  if p_user = me then raise exception 'You cannot reopen your own timesheet. Ask your approver.'; end if;
  if p_date > public.org_today() then raise exception 'A future date cannot be reopened.'; end if;
  if not exists (select 1 from public.profiles where id = p_user and active and tracks_time) then
    raise exception 'This person does not use timesheets.';
  end if;
  route := public._approval_route(p_user);
  if not public.can_decide_request(p_user, route) then
    raise exception 'Only this person''s approver can reopen a frozen timesheet.';
  end if;
  if note is null then raise exception 'Please give a reason for reopening this timesheet.'; end if;

  select * into s from public.daily_timesheets where user_id = p_user and work_date = p_date for update;
  if found then
    if s.status not in ('draft', 'changes') then
      raise exception 'Only a timesheet that was not submitted (or was sent back) can be reopened. This one is %.', s.status;
    end if;
    if now() < greatest(public.timesheet_deadline(p_date), coalesce(s.correction_until, '-infinity'::timestamptz)) then
      raise exception 'This timesheet is not frozen. The employee can still change it.';
    end if;
  elsif now() < public.timesheet_deadline(p_date) then
    raise exception 'This timesheet is not frozen. The employee can still change it.';
  end if;

  select coalesce(ts_correction_window_days, 2) into cwin from public.org_settings;
  until_ := now() + make_interval(days => cwin);

  perform set_config('app.ts_internal', 'on', true);
  insert into public.daily_timesheets(user_id, work_date) values (p_user, p_date)
    on conflict (user_id, work_date) do nothing;
  update public.daily_timesheets set correction_until = until_, updated_at = now()
   where user_id = p_user and work_date = p_date
  returning * into s;
  perform set_config('app.ts_internal', 'off', true);

  perform public._log_timesheet(s.id, p_user, p_date, 'Reopened for correction', s.status::text, s.status::text,
    format('%s (open until %s %s)', note, to_char(until_ at time zone tz, 'DD Mon YYYY HH24:MI'), tz));

  select full_name into actor from public.profiles where id = me;
  select full_name into emp   from public.profiles where id = p_user;
  perform public._notify(p_user, 'changes',
    format('%s reopened your timesheet for %s until %s. "%s"', actor, p_date, to_char(until_ at time zone tz, 'DD Mon HH24:MI'), note),
    '/timesheet?date=' || p_date);
  perform public._audit('Timesheet reopened', format('%s — %s, until %s: %s', emp, p_date, to_char(until_ at time zone tz, 'DD Mon YYYY HH24:MI'), note));
  return until_;
end $$;

-- =====================================================================
-- 8. Day-by-day status (for the timesheet page, history and dashboards).
--    Days without a timesheet are reported as not started / missing —
--    nothing is ever shown as submitted unless it was.
--
--    state: not_tracked | before_start | future | leave | holiday | non_working
--         | not_started | draft | submitted | approved | rejected | changes
--         | frozen (unsubmitted entries, window over) | missing (no entries, window over)
-- =====================================================================
create or replace function public.timesheet_calendar(p_from date, p_to date, p_user uuid default null)
returns table (
  work_date date, state text, required boolean, holiday_name text, on_leave boolean, leave_half text,
  expected_minutes int, entry_count int, worked_minutes int,
  deadline timestamptz, correction_until timestamptz, edit_until timestamptz, editable boolean
)
language plpgsql stable security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  u     uuid := coalesce(p_user, auth.uid());
  today date := public.org_today();
  tz    text := public.org_tz();
  hpd   numeric;
  wd    smallint[];
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if u <> me and not (public.manages(u) or public.is_role('hr', 'leadership')
                      or (public.is_role('admin') and public._leave_manager(u) is null)) then
    raise exception 'Not allowed.';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 92 then
    raise exception 'Choose a date range of up to 93 days.';
  end if;
  select hours_per_day, coalesce(working_weekdays, '{1,2,3,4,5}') into hpd, wd from public.org_settings;

  return query
  with prof as (
    select p.tracks_time, (p.created_at at time zone tz)::date as joined from public.profiles p where p.id = u
  ),
  days as (select g::date as d from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') g),
  ent as (
    select t.work_date as d, count(*)::int as n,
           coalesce(sum(extract(epoch from (t.end_time - t.start_time)) / 60 - t.break_min), 0)::int as mins
    from public.time_entries t
    where t.user_id = u and t.work_date between p_from and p_to
    group by t.work_date
  ),
  lv as (
    select x.d,
           bool_or(l.half = 'none') as full_day,
           max(case when l.half <> 'none' then l.half end) as half
    from days x
    join public.leave_requests l
      on l.user_id = u and l.status = 'approved' and x.d between l.start_date and l.end_date
    group by x.d
  ),
  base as (
    select x.d,
           h.name as hol,
           coalesce(lv.full_day, false) as full_leave,
           lv.half,
           extract(isodow from x.d)::smallint = any (wd) as weekday_ok,
           s.id as sid, s.status::text as st, s.correction_until as cu, s.edit_until as eu,
           coalesce(e.n, 0) as n, coalesce(e.mins, 0) as mins,
           public.timesheet_deadline(x.d) as dl,
           pr.tracks_time as tracks, pr.joined
    from days x
    cross join prof pr
    left join public.holidays h on h.holiday_date = x.d
    left join lv on lv.d = x.d
    left join public.daily_timesheets s on s.user_id = u and s.work_date = x.d
    left join ent e on e.d = x.d
  ),
  calc as (
    select b.*,
           greatest(b.dl, coalesce(b.cu, '-infinity'::timestamptz)) as eff,
           (b.tracks and b.d >= b.joined and b.weekday_ok and b.hol is null and not b.full_leave) as req
    from base b
  )
  select c.d,
         case
           when not c.tracks then 'not_tracked'
           when c.d > today then 'future'
           when c.st in ('submitted', 'approved', 'rejected') then c.st
           when c.st = 'changes' then case when now() < c.eff then 'changes' else 'frozen' end
           when not c.req then
             case when c.n > 0 and now() < c.eff then 'draft'
                  when c.full_leave then 'leave'
                  when c.hol is not null then 'holiday'
                  when c.d < c.joined then 'before_start'
                  else 'non_working' end
           when c.n = 0 then case when now() < c.eff then 'not_started' else 'missing' end
           else case when now() < c.eff then 'draft' else 'frozen' end
         end,
         c.req,
         c.hol,
         c.full_leave,
         c.half,
         case when c.req then round(hpd * 60 * case when c.half is not null then 0.5 else 1 end)::int else 0 end,
         c.n,
         c.mins,
         c.dl,
         c.cu,
         c.eu,
         (u = me and c.d <= today and public._ts_lock_reason(u, c.d) is null)
  from calc c
  order by c.d;
end $$;


-- Frozen / missing days of the people the caller approves (approvals page),
-- so an approver can decide whether to reopen one. Same routing as approvals:
-- line manager -> direct reports; HR -> managers, PMs, leadership; admin ->
-- people without an active line manager. Nobody sees their own days here.
create or replace function public.team_frozen_days(p_days int default 30)
returns table (user_id uuid, full_name text, work_date date, state text, entry_count int, worked_minutes int)
language plpgsql stable security definer set search_path = '' as $$
declare
  u     record;
  today date := public.org_today();
  n     int := least(greatest(coalesce(p_days, 30), 1), 62);
begin
  if auth.uid() is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  for u in
    select p.id, p.full_name from public.profiles p
    where p.active and p.tracks_time and p.id <> auth.uid()
      and public.can_decide_request(p.id, public._approval_route(p.id))
    order by p.full_name
  loop
    return query
      select u.id, u.full_name, c.work_date, c.state, c.entry_count, c.worked_minutes
      from public.timesheet_calendar(today - (n - 1), today, u.id) c
      where c.state in ('frozen', 'missing');
  end loop;
end $$;

-- =====================================================================
-- 9. Projects: read access only for people who work with the project
-- =====================================================================
-- Before: every member could read every project (projects_read = is_member()).
-- Now: HR / leadership / admin -> all; the project's PM; anyone who is or was
-- on its team or logged time on it; line managers of people who logged time
-- on it (they review those timesheets).
create or replace function public.can_read_project(p_project uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(public.is_member() and (
       public.is_role('hr', 'leadership', 'admin')
    or exists (select 1 from public.projects p where p.id = p_project and p.pm_id = auth.uid())
    or exists (select 1 from public.project_members m where m.project_id = p_project and m.employee_id = auth.uid())
    or exists (select 1 from public.time_entries t where t.project_id = p_project and t.user_id = auth.uid())
    or exists (select 1 from public.time_entries t join public.profiles e on e.id = t.user_id
               where t.project_id = p_project and e.manager_id = auth.uid())), false)
$$;

drop policy if exists projects_read on public.projects;
create policy projects_read on public.projects for select to authenticated
  using (public.can_read_project(id));

-- Totals only, and only for projects the caller may read.
create or replace function public.project_hours()
returns table (project_id uuid, approved_hours numeric, pending_hours numeric)
language sql stable security definer set search_path = '' as $$
  select t.project_id,
         coalesce(sum(extract(epoch from (t.end_time - t.start_time)) / 3600 - t.break_min / 60.0)
                  filter (where t.status = 'approved'), 0),
         coalesce(sum(extract(epoch from (t.end_time - t.start_time)) / 3600 - t.break_min / 60.0)
                  filter (where t.status = 'submitted'), 0)
  from public.time_entries t
  where public.is_member()
    and t.project_id in (select p.id from public.projects p where public.can_read_project(p.id))
  group by t.project_id
$$;

-- The logged-in user's currently running projects (dashboard "My Active Projects").
--   active project + ACTIVE assignment + started (or no start date)
--   Overdue projects stay listed until archived (the deadline does not close them).
-- Teammates: name and position only — no e-mail, leave, timesheets or HR data.
create or replace function public.my_active_projects()
returns table (
  id uuid, code text, name text, description text, status text, start_date date, deadline date,
  pm_name text, assigned_at timestamptz, team_count int, team jsonb,
  planned_hours numeric, effort_hours numeric, my_hours numeric, overdue boolean
)
language sql stable security definer set search_path = '' as $$
  with ctx as (select auth.uid() as uid, public.org_today() as today),
  mine as (
    select p.*, m.assigned_at as my_assigned_at
    from public.projects p
    join public.project_members m on m.project_id = p.id and m.active
    join ctx on m.employee_id = ctx.uid
    where public.is_member()
      and p.status = 'active'
      and (p.start_date is null or p.start_date <= ctx.today)
  ),
  team as (
    select t.project_id,
           count(*)::int as n,
           jsonb_agg(jsonb_build_object('name', tp.full_name, 'position', tp.position, 'is_me', tp.id = (select uid from ctx))
                     order by tp.full_name) as people
    from public.project_members t
    join public.profiles tp on tp.id = t.employee_id and tp.active
    where t.active and t.project_id in (select mine.id from mine)
    group by t.project_id
  ),
  hrs as (
    select t.project_id,
           coalesce(sum(extract(epoch from (t.end_time - t.start_time)) / 3600 - t.break_min / 60.0)
                    filter (where t.status = 'approved'), 0) as approved,
           coalesce(sum(extract(epoch from (t.end_time - t.start_time)) / 3600 - t.break_min / 60.0)
                    filter (where t.user_id = (select uid from ctx)), 0) as mine
    from public.time_entries t
    where t.project_id in (select mine.id from mine)
    group by t.project_id
  )
  select x.id, x.code, x.name, x.description, x.status, x.start_date, x.deadline,
         pm.full_name, x.my_assigned_at,
         coalesce(tm.n, 0), coalesce(tm.people, '[]'::jsonb),
         x.planned_hours,
         round((x.prior_hours + coalesce(h.approved, 0))::numeric, 1),
         round(coalesce(h.mine, 0)::numeric, 1),
         (x.deadline is not null and x.deadline < (select today from ctx))
  from mine x
  left join public.profiles pm on pm.id = x.pm_id
  left join team tm on tm.project_id = x.id
  left join hrs h on h.project_id = x.id
  order by (x.deadline is null), x.deadline, x.code
$$;

-- =====================================================================
-- 10. Existing data
-- =====================================================================
-- Corrections an approver already requested before this migration keep a
-- fair window instead of freezing the moment this runs.
update public.daily_timesheets s
   set correction_until = now() + make_interval(days => coalesce((select ts_correction_window_days from public.org_settings), 2))
 where s.status = 'changes' and s.correction_until is null;

-- =====================================================================
-- 11. Indexes (only ones that do not exist yet)
--   daily_timesheets(user_id, work_date): already the unique constraint index
--   time_entries(user_id, work_date):     time_entries_user_date_idx (0005)
--   project_members(project_id, employee_id) where active: project_members_one_active (0005)
--   project_members(employee_id) where active:             project_members_employee_idx (0005)
-- =====================================================================
create index if not exists project_members_employee_project_idx on public.project_members(employee_id, project_id);
create index if not exists time_entries_user_project_idx        on public.time_entries(user_id, project_id);
create index if not exists notifications_user_created_idx       on public.notifications(user_id, created_at desc);
create index if not exists leave_requests_approved_user_idx     on public.leave_requests(user_id, start_date, end_date) where status = 'approved';
create index if not exists daily_timesheets_changes_idx         on public.daily_timesheets(user_id, work_date) where status = 'changes';

-- =====================================================================
-- 12. Function privileges
-- (Supabase grants EXECUTE on new public functions to anon by default.)
-- =====================================================================
revoke execute on function
  public._ts_lock_reason(uuid, date)
from anon, authenticated, public;

revoke execute on function
  public.org_tz(), public.timesheet_deadline(date), public.is_working_day(date),
  public.timesheet_calendar(date, date, uuid), public.reopen_timesheet_day(uuid, date, text),
  public.team_frozen_days(int),
  public.can_read_project(uuid), public.my_active_projects(), public.project_hours(),
  public.timesheet_day_editable(uuid, date), public.submit_timesheet_day(date),
  public.decide_timesheet_day(uuid, date, text, text), public.working_days(date, date)
from anon, public;

grant execute on function
  public.org_tz(), public.timesheet_deadline(date), public.is_working_day(date),
  public.timesheet_calendar(date, date, uuid), public.reopen_timesheet_day(uuid, date, text),
  public.team_frozen_days(int),
  public.can_read_project(uuid), public.my_active_projects(), public.project_hours(),
  public.timesheet_day_editable(uuid, date), public.submit_timesheet_day(date),
  public.decide_timesheet_day(uuid, date, text, text), public.working_days(date, date)
to authenticated;

commit;

notify pgrst, 'reload schema';
