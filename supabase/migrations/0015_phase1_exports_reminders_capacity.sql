-- =====================================================================
-- 0015 — Exports, capacity forecast and reminders (UPDATE 0015, Phase 1)
--
-- PREREQUISITES
--   * 0001 … 0014 applied (0014 = 0014_privacy_notifications_working_days.sql).
--     This file STOPS, changing nothing, if 0014 is missing or if 0015 has
--     already been applied.
--   * Take a backup first and rehearse on a staging copy.
--
-- One transaction: it either all applies or nothing changes.
-- Never edits 0001–0014. No table is dropped, no existing row is changed
-- (org_settings only gains columns with safe defaults: reminders start OFF).
--
-- WHAT CHANGES
--   1. capacity_forecast(from, to, scope, project): scheduled, approved-leave,
--      pending-leave and available minutes per person per ISO week.
--      Scope 'team'    — an approver's validly assigned people (Manager, CHRO, CEO).
--      Scope 'org'     — everyone with a personal workflow (HR, CHRO, CEO).
--      Scope 'project' — a project's active team and its PM (that PM; HR, CHRO, CEO).
--   2. Read-only exports, each checked here, not only in the app:
--      payroll_export(from, to)          HR, CHRO   (audited)
--      leave_balances_export(year)       HR, CHRO   (audited)
--      project_effort_export(from, to)   PM (own projects); HR, CHRO, CEO (all)
--   3. Reminders: org_settings gains reminder settings (OFF by default);
--      reminder_log records every reminder so each person gets at most one of
--      each kind per day; reminders_due() and record_reminder() are callable
--      only by the server's service role (the scheduled job), never by users.
--      save_reminder_settings() is for an active System Administrator.
-- =====================================================================

begin;

-- =====================================================================
-- 0. Pre-flight
-- =====================================================================
do $pre$
begin
  if to_regprocedure('public._profile_visible(uuid)') is null then
    raise exception 'UPDATE 0015 STOPPED — nothing was changed. Apply 0014_privacy_notifications_working_days.sql first.';
  end if;
  if to_regprocedure('public.capacity_forecast(date,date,text,uuid)') is not null then
    raise exception 'UPDATE 0015 STOPPED — nothing was changed. 0015 has already been applied to this database.';
  end if;
end $pre$;

-- =====================================================================
-- 1. Capacity forecast
-- =====================================================================
create function public.capacity_forecast(p_from date, p_to date, p_scope text, p_project uuid default null)
returns table(user_id uuid, full_name text, department text, role text, week_start date,
              working_minutes integer, leave_minutes integer, pending_minutes integer, available_minutes integer)
language plpgsql stable security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  my_role public.app_role;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 92 then
    raise exception 'Choose a range of at most 13 weeks.';
  end if;
  select p.role into my_role from public.profiles p where p.id = me;

  if p_scope = 'team' then
    if my_role not in ('manager', 'chro', 'ceo') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'org' then
    if not public.is_role('hr', 'chro', 'ceo') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'project' then
    if p_project is null or not exists (
         select 1 from public.projects pr
         where pr.id = p_project and (pr.pm_id = me or public.is_role('hr', 'chro', 'ceo'))) then
      raise exception 'Not allowed.';
    end if;
  else
    raise exception 'Unknown scope.';
  end if;

  return query
  with people as (
    select p.id, p.full_name, coalesce(nullif(btrim(p.department), ''), 'Unassigned') as dept, p.role::text as r
    from public.profiles p
    where p.active and public._has_personal_workflow(p.id)
      and case p_scope
            when 'team' then public._assigned_approver(p.id) = me
            when 'org'  then true
            else p.id in (select m.employee_id from public.project_members m where m.project_id = p_project and m.active
                          union
                          select pr.pm_id from public.projects pr where pr.id = p_project)
          end
  ),
  days as (
    select pe.id, pe.full_name, pe.dept, pe.r, g::date as d,
           public.employee_working_minutes(pe.id, g::date) as wm,
           public.employee_leave_minutes(pe.id, g::date)   as lm
    from people pe
    cross join generate_series(p_from, p_to, interval '1 day') g
  ),
  withpend as (
    select x.*,
           coalesce((select sum(public._leave_session_minutes(x.id, x.d, l.half))
                     from public.leave_requests l
                     where l.user_id = x.id and l.status = 'pending'
                       and l.start_date <= x.d and l.end_date >= x.d), 0)::int as pm
    from days x
  )
  select w.id, w.full_name, w.dept, w.r, date_trunc('week', w.d)::date,
         sum(w.wm)::int,
         sum(least(w.lm, w.wm))::int,
         sum(least(w.pm, greatest(0, w.wm - w.lm)))::int,
         sum(greatest(0, w.wm - w.lm))::int
  from withpend w
  group by w.id, w.full_name, w.dept, w.r, date_trunc('week', w.d)
  order by 5, 2;
end $$;
revoke all on function public.capacity_forecast(date, date, text, uuid) from public, anon;
grant execute on function public.capacity_forecast(date, date, text, uuid) to authenticated;

-- =====================================================================
-- 2. Exports
-- =====================================================================
create function public.payroll_export(p_from date, p_to date)
returns table(user_id uuid, emp_no text, full_name text, email text, department text, team text, job_position text,
              role text, tracks_time boolean, scheduled_minutes integer, approved_minutes integer,
              pending_minutes integer, leave_days jsonb, leave_minutes integer, unsubmitted_days integer)
language plpgsql volatile security definer set search_path = '' as $$
declare
  last_closed date := least(p_to, public.org_today() - 1);
begin
  if auth.uid() is null or not public.is_member() or not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can export payroll data.';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 92 then
    raise exception 'Choose a range of at most 3 months.';
  end if;
  perform public._audit('Payroll export', format('%s to %s', p_from, p_to));

  return query
  select p.id, p.emp_no, p.full_name, p.email, p.department, p.team, p.position, p.role::text, p.tracks_time,
         (select coalesce(sum(public.employee_working_minutes(p.id, g::date)), 0)::int
            from generate_series(p_from, p_to, interval '1 day') g),
         (select coalesce(sum(extract(epoch from (t.end_time - t.start_time)) / 60 - t.break_min), 0)::int
            from public.time_entries t
           where t.user_id = p.id and t.work_date between p_from and p_to and t.status = 'approved'),
         (select coalesce(sum(extract(epoch from (t.end_time - t.start_time)) / 60 - t.break_min), 0)::int
            from public.time_entries t
           where t.user_id = p.id and t.work_date between p_from and p_to and t.status = 'submitted'),
         coalesce((select jsonb_object_agg(x.lt, x.days)
                     from (select r.leave_type::text as lt,
                                  sum(case when r.leave_session = 'full' then 1 else 0.5 end) as days
                             from public.leave_time_records r
                            where r.user_id = p.id and r.status = 'active' and r.work_date between p_from and p_to
                            group by r.leave_type) x), '{}'::jsonb),
         (select coalesce(sum(r.leave_minutes), 0)::int from public.leave_time_records r
           where r.user_id = p.id and r.status = 'active' and r.work_date between p_from and p_to),
         case when not p.tracks_time or last_closed < p_from then 0 else
           (select count(*)::int from generate_series(p_from, last_closed, interval '1 day') g
             where public.employee_working_minutes(p.id, g::date) > public.employee_leave_minutes(p.id, g::date)
               and not exists (select 1 from public.daily_timesheets s
                                where s.user_id = p.id and s.work_date = g::date
                                  and s.status in ('submitted', 'approved')))
         end
  from public.profiles p
  where public._has_personal_workflow(p.id)
    and (p.active or exists (select 1 from public.time_entries t where t.user_id = p.id and t.work_date between p_from and p_to)
                  or exists (select 1 from public.leave_time_records r where r.user_id = p.id and r.status = 'active' and r.work_date between p_from and p_to))
  order by p.department nulls last, p.full_name;
end $$;
revoke all on function public.payroll_export(date, date) from public, anon;
grant execute on function public.payroll_export(date, date) to authenticated;

create function public.leave_balances_export(p_year integer)
returns table(user_id uuid, emp_no text, full_name text, department text, role text, active boolean,
              leave_type text, allocated numeric, used numeric, pending numeric, remaining numeric)
language plpgsql volatile security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() or not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can export leave balances.';
  end if;
  if p_year is null or p_year < 2000 or p_year > 2100 then raise exception 'Choose a valid year.'; end if;
  perform public._audit('Leave balances export', p_year::text);
  return query
  select p.id, p.emp_no, p.full_name, p.department, p.role::text, p.active,
         b.type::text, b.allocated, b.used, b.pending, b.remaining
  from public.profiles p
  cross join lateral public.leave_balance(p.id, p_year) b
  where p.active and public._has_personal_workflow(p.id)
  order by p.department nulls last, p.full_name, b.type;
end $$;
revoke all on function public.leave_balances_export(integer) from public, anon;
grant execute on function public.leave_balances_export(integer) to authenticated;

create function public.project_effort_export(p_from date, p_to date)
returns table(project_id uuid, code text, project_name text, project_status text, pm_name text,
              start_date date, deadline date, planned_hours numeric, prior_hours numeric,
              employee_id uuid, employee_name text, department text,
              approved_minutes integer, pending_minutes integer, draft_minutes integer)
language plpgsql stable security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  sees_all boolean := public.is_role('hr', 'chro', 'ceo');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not (sees_all or public.is_role('pm')) then raise exception 'Not allowed.'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then
    raise exception 'Choose a range of at most 13 months.';
  end if;
  return query
  select pr.id, pr.code, pr.name, pr.status::text, pm.full_name, pr.start_date, pr.deadline,
         pr.planned_hours::numeric, pr.prior_hours::numeric,
         e.id, e.full_name, e.department,
         coalesce(sum(case when t.status = 'approved'  then extract(epoch from (t.end_time - t.start_time)) / 60 - t.break_min end), 0)::int,
         coalesce(sum(case when t.status = 'submitted' then extract(epoch from (t.end_time - t.start_time)) / 60 - t.break_min end), 0)::int,
         coalesce(sum(case when t.status in ('draft', 'changes') then extract(epoch from (t.end_time - t.start_time)) / 60 - t.break_min end), 0)::int
  from public.projects pr
  join public.profiles pm on pm.id = pr.pm_id
  join public.time_entries t on t.project_id = pr.id and t.work_date between p_from and p_to
  join public.profiles e on e.id = t.user_id
  where sees_all or pr.pm_id = me
  group by pr.id, pr.code, pr.name, pr.status, pm.full_name, pr.start_date, pr.deadline, pr.planned_hours, pr.prior_hours,
           e.id, e.full_name, e.department
  order by pr.code, e.full_name;
end $$;
revoke all on function public.project_effort_export(date, date) from public, anon;
grant execute on function public.project_effort_export(date, date) to authenticated;

-- =====================================================================
-- 3. Reminders
-- =====================================================================
alter table public.org_settings
  add column reminders_enabled       boolean  not null default false,
  add column reminder_hour           smallint not null default 17,
  add column reminder_email          boolean  not null default true,
  add column reminder_slack          boolean  not null default false,
  add column approval_reminder_hours integer  not null default 24;
alter table public.org_settings
  add constraint org_settings_reminder_hour_chk  check (reminder_hour between 0 and 23),
  add constraint org_settings_reminder_wait_chk  check (approval_reminder_hours between 1 and 168);

create table public.reminder_log (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references public.profiles(id) on delete cascade,
  kind       text not null check (kind in ('timesheet_missing', 'approvals_waiting')),
  ref_date   date not null,
  channel    text not null check (channel in ('app', 'email', 'slack')),
  status     text not null check (status in ('sent', 'failed', 'skipped')),
  detail     text check (detail is null or char_length(detail) <= 300),
  created_at timestamptz not null default now(),
  constraint reminder_log_once unique (user_id, kind, ref_date, channel)
);
create index reminder_log_created_idx on public.reminder_log(created_at desc);
alter table public.reminder_log enable row level security;
-- Only an active System Administrator can read the log (for the System Settings page);
-- nobody writes it directly: record_reminder() is the only way in.
create policy reminder_log_read on public.reminder_log for select to authenticated
  using (public.is_active_admin());
revoke all on public.reminder_log from anon, authenticated;
grant select on public.reminder_log to authenticated;

create function public.save_reminder_settings(p_enabled boolean, p_hour integer, p_email boolean, p_slack boolean, p_wait_hours integer)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_active_admin() then
    raise exception 'Only an active System Administrator can change reminder settings.';
  end if;
  if p_hour is null or p_hour < 0 or p_hour > 23 then raise exception 'The reminder hour must be between 0 and 23.'; end if;
  if p_wait_hours is null or p_wait_hours < 1 or p_wait_hours > 168 then
    raise exception 'Approval reminders must wait between 1 and 168 hours.';
  end if;
  update public.org_settings
     set reminders_enabled = coalesce(p_enabled, false), reminder_hour = p_hour,
         reminder_email = coalesce(p_email, false), reminder_slack = coalesce(p_slack, false),
         approval_reminder_hours = p_wait_hours
   where id;
  perform public._audit('Reminder settings changed',
    format('%s; at %s:00; email %s; Slack %s; approvals after %s h',
           case when p_enabled then 'on' else 'off' end, lpad(p_hour::text, 2, '0'),
           case when p_email then 'on' else 'off' end, case when p_slack then 'on' else 'off' end, p_wait_hours));
end $$;
revoke all on function public.save_reminder_settings(boolean, integer, boolean, boolean, integer) from public, anon;
grant execute on function public.save_reminder_settings(boolean, integer, boolean, boolean, integer) to authenticated;

-- The scheduled reminder job reads the reminder settings with the service role
-- (Supabase grants this by default; stated here so the job never depends on it).
grant select on public.org_settings to service_role;

-- Who should be reminded today. Server-only (service role, no user JWT).
-- A person already reminded in-app for this kind and day is left out, so runs can repeat safely.
create function public.reminders_due(p_date date)
returns table(user_id uuid, email text, full_name text, kind text, item_count integer, message text, link text)
language plpgsql stable security definer set search_path = '' as $$
declare
  wait_hours int;
begin
  if auth.uid() is not null then raise exception 'Not allowed.'; end if;
  if p_date is null then raise exception 'A date is required.'; end if;
  select approval_reminder_hours into wait_hours from public.org_settings where id;

  return query
  -- 1. Today's timesheet not submitted (working day, not fully on leave, has an approver)
  select p.id, p.email, p.full_name, 'timesheet_missing'::text, 1,
         format('Your timesheet for %s has not been submitted yet. Log your work and submit it before you finish for the day.', to_char(p_date, 'Dy DD Mon')),
         '/timesheet'::text
  from public.profiles p
  where p.active and p.tracks_time and public._has_personal_workflow(p.id)
    and public._assigned_approver(p.id) is not null
    and public.employee_working_minutes(p.id, p_date) > public.employee_leave_minutes(p.id, p_date)
    and not exists (select 1 from public.daily_timesheets s
                     where s.user_id = p.id and s.work_date = p_date
                       and s.status in ('submitted', 'approved', 'rejected'))
    and not exists (select 1 from public.reminder_log g
                     where g.user_id = p.id and g.kind = 'timesheet_missing' and g.ref_date = p_date and g.channel = 'app')
  union all
  -- 2. Requests waiting longer than the configured hours for this approver
  select a.id, a.email, a.full_name, 'approvals_waiting'::text, w.n::int,
         format('%s request(s) have been waiting for your decision for more than %s hours.', w.n, wait_hours),
         '/approvals'::text
  from public.profiles a
  join lateral (
    select (select count(*) from public.leave_requests l
             where l.status = 'pending' and coalesce(l.last_submitted_at, l.submitted_at, l.created_at) < now() - make_interval(hours => wait_hours)
               and public._assigned_approver(l.user_id) = a.id)
         + (select count(*) from public.daily_timesheets s
             where s.status = 'submitted' and coalesce(s.last_submitted_at, s.submitted_at) < now() - make_interval(hours => wait_hours)
               and public._assigned_approver(s.user_id) = a.id)
         + (select count(*) from public.leave_cancellation_requests c
             where c.status = 'pending' and c.requested_at < now() - make_interval(hours => wait_hours)
               and public._assigned_approver(c.requested_by) = a.id) as n
  ) w on true
  where a.active and a.role in ('manager', 'chro', 'ceo') and w.n > 0
    and not exists (select 1 from public.reminder_log g
                     where g.user_id = a.id and g.kind = 'approvals_waiting' and g.ref_date = p_date and g.channel = 'app')
  order by 4, 3;
end $$;
revoke all on function public.reminders_due(date) from public, anon, authenticated;
grant execute on function public.reminders_due(date) to service_role;

-- Records one reminder. For the in-app channel it also creates the notification.
-- Returns false when that reminder was already recorded (another run got there first).
create function public.record_reminder(p_user uuid, p_kind text, p_date date, p_channel text, p_status text,
                                       p_detail text default null, p_text text default null, p_link text default null)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  n int;
begin
  if auth.uid() is not null then raise exception 'Not allowed.'; end if;
  insert into public.reminder_log(user_id, kind, ref_date, channel, status, detail)
  values (p_user, p_kind, p_date, p_channel, p_status, left(p_detail, 300))
  on conflict on constraint reminder_log_once do nothing;
  get diagnostics n = row_count;
  if n = 1 and p_channel = 'app' and p_status = 'sent' and p_text is not null then
    perform public._notify(p_user, 'reminder', p_text, p_link);
  end if;
  return n = 1;
end $$;
revoke all on function public.record_reminder(uuid, text, date, text, text, text, text, text) from public, anon, authenticated;
grant execute on function public.record_reminder(uuid, text, date, text, text, text, text, text) to service_role;

do $sum$
begin
  raise notice 'UPDATE 0015 applied: capacity forecast, payroll / leave-balance / project-effort exports, and reminders (off until a System Administrator turns them on).';
end $sum$;

commit;

notify pgrst, 'reload schema';
