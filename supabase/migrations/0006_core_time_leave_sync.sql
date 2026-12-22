-- =====================================================================
-- 0006 — Core Business Logic & Data Synchronisation
--
-- Run AFTER 0001 … 0005, once, in Supabase: SQL Editor -> New query ->
-- paste -> Run. The whole file runs in one transaction: it either all
-- applies or nothing changes (except the final `notify`, which is harmless).
--
-- SAFE for a live database:
--   * no table is dropped, no business row is deleted
--   * new columns and tables are added; existing data is back-filled
--   * functions are replaced in place (CREATE OR REPLACE)
--   * all IDs, foreign keys and approval history are preserved
--   * every synchronising / back-fill step is idempotent (safe to re-run)
--
-- WHAT THIS RELEASE ADDS (see docs/UPDATE-0006.md for the full write-up):
--   1. A configurable working-schedule engine (org default + per-employee,
--      effective-dated overrides), computed in integer minutes.
--   2. Configurable, bounded timesheet backdating (default 0 = today only).
--   3. System-managed leave-time records so approved leave shows as absence
--      minutes WITHOUT inventing fake "Annual Leave" projects.
--   4. Work/leave conflict detection and an authorised resolution trail.
--   5. An approval-based cancellation workflow for APPROVED leave.
--   6. Year-accurate (cross-year) leave balances.
--   7. Schedule-aware team clash preview and availability RPCs.
--
-- PREREQUISITES: migrations 0001–0005 already applied.
-- RECOVERY: this migration is one transaction. If it raises, nothing is
--   committed — fix the cause and re-run. The historical back-fill
--   (section 11) is idempotent and can also be re-run on its own.
-- ROLLBACK: not claimed as automatic. To undo, restore from the backup you
--   took before applying (see docs/UPDATE-0006.md § Migration instructions).
-- =====================================================================

begin;

-- =====================================================================
-- 1. Working-schedule configuration on org_settings
-- =====================================================================
-- Working time is stored as minutes-from-midnight so there is no floating
-- point and no time-zone ambiguity. work_days holds ISO day numbers
-- (1 = Monday … 7 = Sunday). Defaults describe a Mon–Fri 09:00–18:00 day
-- with a 13:00–14:00 unpaid break (= 8 scheduled hours). Section 1b then
-- re-derives the break/end from the CURRENT hours_per_day so the scheduled
-- total always matches the organisation's existing working-hour figure.

alter table public.org_settings add column if not exists work_days        smallint[] not null default '{1,2,3,4,5}';
alter table public.org_settings add column if not exists day_start_min     int not null default 540;   -- 09:00
alter table public.org_settings add column if not exists break_start_min   int not null default 780;   -- 13:00
alter table public.org_settings add column if not exists break_end_min     int not null default 840;   -- 14:00
alter table public.org_settings add column if not exists day_end_min       int not null default 1080;  -- 18:00
alter table public.org_settings add column if not exists timesheet_backdate_days int not null default 0;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'org_settings_schedule_chk') then
    alter table public.org_settings add constraint org_settings_schedule_chk check (
      day_start_min >= 0 and day_end_min <= 1440
      and day_start_min <= break_start_min and break_start_min <= break_end_min and break_end_min <= day_end_min
      and day_end_min > day_start_min
      and (break_end_min - break_start_min) < (day_end_min - day_start_min)
    );
  end if;
  if not exists (select 1 from pg_constraint where conname = 'org_settings_backdate_chk') then
    alter table public.org_settings add constraint org_settings_backdate_chk check (timesheet_backdate_days between 0 and 30);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'org_settings_workdays_chk') then
    alter table public.org_settings add constraint org_settings_workdays_chk check (
      array_length(work_days, 1) between 1 and 7
      and work_days <@ array[1,2,3,4,5,6,7]::smallint[]
    );
  end if;
end $$;

-- 1b. Back-fill the schedule so the scheduled working minutes equal the
--     organisation's current hours_per_day (never silently change the total).
--     Start at 09:00 when the hours fit. Move the start earlier as needed,
--     keeping up to 60 minutes of break for days of at least six hours.
do $$
declare
  total int;
  am    int;
  brk   int;
  starts int;
begin
  select round(hours_per_day * 60)::int into total from public.org_settings where id;
  if total is null then total := 480; end if;
  total := greatest(60, least(total, 1440));
  brk := case when total >= 360 then least(60, 1440 - total) else 0 end;
  starts := least(540, 1440 - total - brk);
  am  := ceil(total / 2.0)::int;
  update public.org_settings
     set day_start_min   = starts,
         break_start_min = starts + am,
         break_end_min   = starts + am + brk,
         day_end_min     = starts + total + brk
   where id;
end $$;

-- =====================================================================
-- 2. Per-employee, effective-dated schedule overrides
-- =====================================================================
create table if not exists public.employee_work_schedules (
  id              uuid primary key default gen_random_uuid(),
  user_id         uuid not null references public.profiles(id) on delete cascade,
  effective_from  date not null,
  work_days       smallint[] not null,
  day_start_min   int not null,
  break_start_min int not null,
  break_end_min   int not null,
  day_end_min     int not null,
  note            text not null default '',
  created_by      uuid references public.profiles(id) on delete set null,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  constraint ews_one_per_date unique (user_id, effective_from),
  constraint ews_times_chk check (
    day_start_min >= 0 and day_end_min <= 1440
    and day_start_min <= break_start_min and break_start_min <= break_end_min and break_end_min <= day_end_min
    and day_end_min > day_start_min
    and (break_end_min - break_start_min) < (day_end_min - day_start_min)
  ),
  constraint ews_workdays_chk check (array_length(work_days, 1) between 1 and 7 and work_days <@ array[1,2,3,4,5,6,7]::smallint[])
);
create index if not exists ews_user_idx on public.employee_work_schedules(user_id, effective_from desc);

-- =====================================================================
-- 2b. New data tables (created up-front so the engine functions below, some
--     of which are SQL-language and validated at creation, can reference them)
-- =====================================================================

-- System-managed leave-time records (approved leave as absence minutes).
create table if not exists public.leave_time_records (
  id                  uuid primary key default gen_random_uuid(),
  leave_request_id    uuid not null references public.leave_requests(id) on delete cascade,
  user_id             uuid not null references public.profiles(id) on delete cascade,
  work_date           date not null,
  leave_type          public.leave_type not null,
  leave_session       text not null check (leave_session in ('full', 'AM', 'PM')),
  leave_minutes       int not null check (leave_minutes >= 0),
  status              text not null default 'active' check (status in ('active', 'revoked')),
  historical_estimate boolean not null default false,  -- back-filled from an unknown past schedule
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  revoked_at          timestamptz,
  constraint ltr_one_per_leave_day unique (leave_request_id, work_date)
);
create index if not exists ltr_user_date_idx on public.leave_time_records(user_id, work_date) where status = 'active';
create index if not exists ltr_leave_idx on public.leave_time_records(leave_request_id);

-- Work / leave conflicts and the entries they reference.
create table if not exists public.time_leave_conflicts (
  id               uuid primary key default gen_random_uuid(),
  user_id          uuid not null references public.profiles(id) on delete cascade,
  work_date        date not null,
  leave_request_id uuid references public.leave_requests(id) on delete cascade,
  conflict_type    text not null default 'work_on_leave' check (conflict_type in ('work_on_leave')),
  status           text not null default 'open' check (status in ('open', 'resolved')),
  detected_at      timestamptz not null default now(),
  resolution_type  text check (resolution_type in ('timesheet_corrected', 'leave_cancelled', 'accepted', 'other')),
  resolution_note  text,
  resolved_by      uuid references public.profiles(id) on delete set null,
  resolved_at      timestamptz,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  constraint tlc_one_per_leave_day unique (user_id, work_date, leave_request_id)
);
create index if not exists tlc_user_idx on public.time_leave_conflicts(user_id, work_date);
create index if not exists tlc_open_idx on public.time_leave_conflicts(status) where status = 'open';

create table if not exists public.time_leave_conflict_entries (
  conflict_id    uuid not null references public.time_leave_conflicts(id) on delete cascade,
  time_entry_id  uuid not null references public.time_entries(id) on delete cascade,
  primary key (conflict_id, time_entry_id)
);

-- Approval-based cancellation of APPROVED leave.
create table if not exists public.leave_cancellation_requests (
  id               uuid primary key default gen_random_uuid(),
  leave_request_id uuid not null references public.leave_requests(id) on delete cascade,
  requested_by     uuid not null references public.profiles(id) on delete cascade,
  request_reason   text not null,
  status           text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  approval_route   text check (approval_route in ('manager', 'hr')),
  requested_at     timestamptz not null default now(),
  decided_by       uuid references public.profiles(id) on delete set null,
  decided_at       timestamptz,
  decision_note    text,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create unique index if not exists lcr_one_pending on public.leave_cancellation_requests(leave_request_id) where status = 'pending';
create index if not exists lcr_route_idx on public.leave_cancellation_requests(approval_route) where status = 'pending';
create index if not exists lcr_user_idx on public.leave_cancellation_requests(requested_by, requested_at desc);

-- =====================================================================
-- 3. Working-schedule engine (all minutes-based)
-- =====================================================================
do $$
begin
  if not exists (select 1 from pg_type where typname = 'work_schedule' and typnamespace = 'public'::regnamespace) then
    create type public.work_schedule as (
      work_days       smallint[],
      day_start_min   int,
      break_start_min int,
      break_end_min   int,
      day_end_min     int,
      is_override     boolean
    );
  end if;
end $$;

-- The effective schedule for an employee on a date: the most recent override
-- that is in force on that date, otherwise the organisation default.
create or replace function public.get_employee_work_schedule(p_user uuid, p_date date)
returns public.work_schedule
language plpgsql stable security definer set search_path = '' as $$
declare
  r public.work_schedule;
begin
  select e.work_days, e.day_start_min, e.break_start_min, e.break_end_min, e.day_end_min, true
    into r
  from public.employee_work_schedules e
  where e.user_id = p_user and e.effective_from <= p_date
  order by e.effective_from desc
  limit 1;
  if found then return r; end if;

  select o.work_days, o.day_start_min, o.break_start_min, o.break_end_min, o.day_end_min, false
    into r
  from public.org_settings o where o.id;
  return r;
end $$;

-- Is p_date a working day for p_user? (scheduled weekday AND not a holiday)
create or replace function public.is_work_day(p_user uuid, p_date date)
returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare
  s public.work_schedule := public.get_employee_work_schedule(p_user, p_date);
begin
  return (extract(isodow from p_date)::smallint = any (s.work_days))
     and not exists (select 1 from public.holidays h where h.holiday_date = p_date);
end $$;

-- Scheduled working minutes for a schedule, for a whole day or one half-session.
create or replace function public.employee_session_minutes(s public.work_schedule, p_session text)
returns int
language sql immutable set search_path = '' as $$
  select case coalesce(p_session, 'full')
           when 'AM'   then s.break_start_min - s.day_start_min
           when 'PM'   then s.day_end_min - s.break_end_min
           else (s.break_start_min - s.day_start_min) + (s.day_end_min - s.break_end_min)
         end
$$;

-- Scheduled working minutes on a single date (0 on non-working days / holidays).
create or replace function public.employee_working_minutes(p_user uuid, p_date date)
returns int
language plpgsql stable security definer set search_path = '' as $$
declare
  s public.work_schedule;
begin
  if not public.is_work_day(p_user, p_date) then return 0; end if;
  s := public.get_employee_work_schedule(p_user, p_date);
  return public.employee_session_minutes(s, 'full');
end $$;

-- Scheduled working minutes across an inclusive date range.
create or replace function public.employee_working_minutes_between(p_user uuid, p_from date, p_to date)
returns int
language plpgsql stable security definer set search_path = '' as $$
declare
  d date;
  total int := 0;
begin
  if p_to < p_from then return 0; end if;
  if p_to - p_from > 400 then raise exception 'Date range is too long.'; end if;
  d := p_from;
  while d <= p_to loop
    total := total + public.employee_working_minutes(p_user, d);
    d := d + 1;
  end loop;
  return total;
end $$;

-- Approved leave minutes already recorded for an employee on a date.
create or replace function public.employee_leave_minutes(p_user uuid, p_date date)
returns int
language sql stable security definer set search_path = '' as $$
  select coalesce(sum(leave_minutes), 0)::int
  from public.leave_time_records
  where user_id = p_user and work_date = p_date and status = 'active'
$$;

-- Confirmed available working minutes = scheduled minus approved leave (never < 0).
create or replace function public.employee_available_minutes(p_user uuid, p_date date)
returns int
language sql stable security definer set search_path = '' as $$
  select greatest(0, public.employee_working_minutes(p_user, p_date) - public.employee_leave_minutes(p_user, p_date))
$$;

-- The caller's own effective schedule for a date (safe for any member to read).
create or replace function public.my_work_schedule(p_date date default null)
returns table (work_days smallint[], day_start_min int, break_start_min int, break_end_min int, day_end_min int, is_override boolean, working_minutes int)
language plpgsql stable security definer set search_path = '' as $$
declare
  d date := coalesce(p_date, public.org_today());
  s public.work_schedule;
begin
  if auth.uid() is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  s := public.get_employee_work_schedule(auth.uid(), d);
  return query select s.work_days, s.day_start_min, s.break_start_min, s.break_end_min, s.day_end_min, s.is_override,
                      public.employee_working_minutes(auth.uid(), d);
end $$;

-- =====================================================================
-- 4. Configurable, bounded timesheet backdating
-- =====================================================================
-- ONE shared eligibility rule, used by the editable check, the entry trigger
-- and the submit function, so the UI, server actions and database agree.
--   today                      -> always open
--   future                     -> never
--   past working day in window -> open when timesheet_backdate_days allows it
-- "window" counts the employee's own working days (schedule + holidays).
create or replace function public.timesheet_date_open(p_user uuid, p_date date)
returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare
  today   date := public.org_today();
  n       int;
  used    int;
begin
  if p_date > today then return false; end if;
  if p_date = today then return true; end if;
  select timesheet_backdate_days into n from public.org_settings where id;
  if coalesce(n, 0) <= 0 then return false; end if;
  if not public.is_work_day(p_user, p_date) then return false; end if;
  -- working days from p_date up to (and including) yesterday
  select count(*) into used
  from generate_series(p_date, today - 1, interval '1 day') g
  where public.is_work_day(p_user, g::date);
  return used <= n;
end $$;

-- Rewritten editable check: a new/draft day is editable when it is today OR an
-- open backdated day; everything else (changes window, 30-minute window,
-- approved/rejected lock) is unchanged from 0003.
create or replace function public.timesheet_day_editable(p_user uuid, p_date date) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(
    p_user = auth.uid() and public.is_member() and
    case
      when s.id is null           then public.timesheet_date_open(p_user, p_date)
      when s.status = 'draft'     then public.timesheet_date_open(p_user, p_date)
      when s.status = 'changes'   then true
      when s.status = 'submitted' then s.reviewed_at is null and now() < s.edit_until
      else false
    end, false)
  from (select 1) one
  left join public.daily_timesheets s on s.user_id = p_user and s.work_date = p_date
$$;

-- =====================================================================
-- 5. System-managed leave-time records (approved leave as absence minutes)
--    (table defined in section 2b)
-- =====================================================================

-- Regenerate the absence records for an approved leave request (idempotent).
-- Returns the number of active records now in place. Also (re)detects conflicts
-- with existing work on those days (section 6).
create or replace function public.sync_leave_time_records(p_leave uuid, p_historical boolean default false)
returns int
language plpgsql security definer set search_path = '' as $$
declare
  r   public.leave_requests;
  s   public.work_schedule;
  d   date;
  sess text;
  mins int;
  n    int := 0;
begin
  select * into r from public.leave_requests where id = p_leave for update;
  if not found then raise exception 'Leave request not found.'; end if;

  -- Only APPROVED leave has official absence records. Anything else -> revoke.
  if r.status <> 'approved' then
    update public.leave_time_records
       set status = 'revoked', revoked_at = coalesce(revoked_at, now()), updated_at = now()
     where leave_request_id = p_leave and status = 'active';
    return 0;
  end if;

  d := r.start_date;
  while d <= r.end_date loop
    if public.is_work_day(r.user_id, d) then
      s := public.get_employee_work_schedule(r.user_id, d);
      sess := case when r.half = 'none' then 'full' else r.half end;
      mins := public.employee_session_minutes(s, sess);
      insert into public.leave_time_records
        (leave_request_id, user_id, work_date, leave_type, leave_session, leave_minutes, status, historical_estimate)
      values (p_leave, r.user_id, d, r.type, sess, mins, 'active', p_historical)
      on conflict (leave_request_id, work_date) do update
        set leave_type = excluded.leave_type, leave_session = excluded.leave_session,
            leave_minutes = excluded.leave_minutes, status = 'active', revoked_at = null,
            historical_estimate = excluded.historical_estimate, updated_at = now();
      n := n + 1;
    end if;
    d := d + 1;
  end loop;

  -- Days covered by this request that still have earlier work entries -> conflicts.
  perform public._detect_leave_conflicts(p_leave);
  return n;
end $$;

-- Revoke (do not delete — keep the audit trail) the active records of a leave.
create or replace function public.revoke_leave_time_records(p_leave uuid)
returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  update public.leave_time_records
     set status = 'revoked', revoked_at = coalesce(revoked_at, now()), updated_at = now()
   where leave_request_id = p_leave and status = 'active';
  get diagnostics n = row_count;
  -- any open conflict tied to this leave is no longer a conflict
  update public.time_leave_conflicts
     set status = 'resolved', resolution_type = 'leave_cancelled',
         resolution_note = coalesce(resolution_note, 'Leave cancelled — conflict cleared automatically.'),
         resolved_at = now(), updated_at = now()
   where leave_request_id = p_leave and status = 'open';
  return n;
end $$;

-- =====================================================================
-- 6. Work / leave conflicts  (tables defined in section 2b)
-- =====================================================================

-- Does a [start,end) window (minutes) overlap the leave session of a schedule?
create or replace function public._entry_hits_leave(
  p_start_min int, p_end_min int, p_session text, s public.work_schedule)
returns boolean
language sql immutable set search_path = '' as $$
  select case coalesce(p_session, 'full')
    when 'AM' then p_start_min < s.break_start_min and p_end_min > s.day_start_min
    when 'PM' then p_start_min < s.day_end_min    and p_end_min > s.break_end_min
    else true   -- full-day leave clashes with any work on the day
  end
$$;

-- Create / refresh the open conflict for an approved leave where earlier work
-- entries overlap the leave session. Existing work is PRESERVED; a conflict is
-- recorded and the affected approver + employee are notified once.
create or replace function public._detect_leave_conflicts(p_leave uuid)
returns int
language plpgsql security definer set search_path = '' as $$
declare
  r      public.leave_requests;
  rec    record;
  cid    uuid;
  s      public.work_schedule;
  n      int := 0;
  who    text;
  route  text;
begin
  select * into r from public.leave_requests where id = p_leave;
  if not found or r.status <> 'approved' then return 0; end if;

  for rec in
    select l.work_date, l.leave_session,
           array_agg(t.id) as entry_ids
    from public.leave_time_records l
    join public.time_entries t
      on t.user_id = l.user_id and t.work_date = l.work_date
     and t.status in ('submitted', 'approved', 'changes', 'rejected', 'draft')
    where l.leave_request_id = p_leave and l.status = 'active'
    group by l.work_date, l.leave_session
  loop
    s := public.get_employee_work_schedule(r.user_id, rec.work_date);
    -- keep only the entries that actually overlap the leave session
    if exists (
      select 1 from public.time_entries t
      where t.id = any (rec.entry_ids)
        and public._entry_hits_leave(
              (extract(epoch from t.start_time) / 60)::int,
              (extract(epoch from t.end_time) / 60)::int,
              rec.leave_session, s)
    ) then
      insert into public.time_leave_conflicts (user_id, work_date, leave_request_id, conflict_type, status)
      values (r.user_id, rec.work_date, p_leave, 'work_on_leave', 'open')
      on conflict (user_id, work_date, leave_request_id) do update
        set status = case when public.time_leave_conflicts.status = 'resolved' and public.time_leave_conflicts.resolution_type = 'accepted'
                          then 'resolved' else 'open' end,
            updated_at = now()
      returning id into cid;

      insert into public.time_leave_conflict_entries (conflict_id, time_entry_id)
      select cid, t.id from public.time_entries t
      where t.id = any (rec.entry_ids)
        and public._entry_hits_leave(
              (extract(epoch from t.start_time) / 60)::int,
              (extract(epoch from t.end_time) / 60)::int,
              rec.leave_session, s)
      on conflict do nothing;
      n := n + 1;
    end if;
  end loop;

  if n > 0 then
    select full_name into who from public.profiles where id = r.user_id;
    route := coalesce(r.approval_route, public._approval_route(r.user_id));
    perform public._notify(r.user_id, 'conflict',
      format('Your approved %s leave overlaps logged work on %s day(s). Please resolve the conflict.', r.type, n), '/timesheet?tab=week');
    perform public._notify_route(r.user_id, route, 'conflict',
      format('%s has %s day(s) where approved leave overlaps logged work. Review the conflict.', who, n), '/approvals?tab=conflicts');
  end if;
  return n;
end $$;

-- Authorised resolution of a conflict. The employee may request a correction /
-- cancellation; an authorised approver (same routing as the request) may accept
-- the conflict or mark it corrected. Nobody edits an approved timesheet directly.
create or replace function public.resolve_time_leave_conflict(p_id uuid, p_action text, p_note text default '')
returns void
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  c     public.time_leave_conflicts;
  route text;
  note  text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_action not in ('accepted', 'timesheet_corrected', 'other') then raise exception 'Invalid resolution.'; end if;
  select * into c from public.time_leave_conflicts where id = p_id for update;
  if not found then raise exception 'Conflict not found.'; end if;
  if c.status <> 'open' then raise exception 'This conflict has already been resolved.'; end if;

  -- who may resolve: an authorised approver of the owner, following the same routing
  route := coalesce((select approval_route from public.leave_requests where id = c.leave_request_id), public._approval_route(c.user_id));
  if not public.can_decide_request(c.user_id, route) then
    raise exception 'Only an authorised approver can resolve this conflict.';
  end if;
  if note is null then raise exception 'Please add a note explaining how the conflict was resolved.'; end if;

  update public.time_leave_conflicts
     set status = 'resolved', resolution_type = p_action, resolution_note = note,
         resolved_by = me, resolved_at = now(), updated_at = now()
   where id = p_id;

  perform public._notify(c.user_id, 'info',
    format('A work/leave conflict on %s was resolved by your approver. "%s"', c.work_date, note), '/timesheet?tab=week');
  perform public._audit('Conflict resolved', format('%s on %s (%s)', (select full_name from public.profiles where id = c.user_id), c.work_date, p_action));
end $$;

-- Reconciliation report (authorised roles): approved leave vs generated records,
-- missing / duplicate records, open conflicts, records needing verification.
create or replace function public.leave_sync_report()
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare res jsonb;
begin
  if not public.is_role('hr', 'leadership', 'admin') then raise exception 'Not allowed.'; end if;
  select jsonb_build_object(
    'approved_leave_requests', (select count(*) from public.leave_requests where status = 'approved'),
    'active_leave_records',    (select count(*) from public.leave_time_records where status = 'active'),
    'revoked_leave_records',   (select count(*) from public.leave_time_records where status = 'revoked'),
    'approved_leave_without_records', (
      select count(*) from public.leave_requests r
      where r.status = 'approved'
        and not exists (select 1 from public.leave_time_records l where l.leave_request_id = r.id and l.status = 'active')
        and public.working_days(r.start_date, r.end_date) > 0),
    'historical_estimates', (select count(*) from public.leave_time_records where status = 'active' and historical_estimate),
    'open_conflicts',       (select count(*) from public.time_leave_conflicts where status = 'open'),
    'pending_cancellations',(select count(*) from public.leave_cancellation_requests where status = 'pending')
  ) into res;
  return res;
end $$;

-- =====================================================================
-- 7. Approved-leave cancellation workflow  (table defined in section 2b)
-- =====================================================================

-- Employee asks to cancel their OWN approved leave. 0006 scope: future leave
-- (not yet started). A pending cancellation does NOT release balance or capacity.
create or replace function public.request_leave_cancellation(p_leave uuid, p_reason text)
returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  me     uuid := auth.uid();
  r      public.leave_requests;
  today  date := public.org_today();
  route  text;
  reason text := nullif(btrim(coalesce(p_reason, '')), '');
  who    text;
  new_id uuid;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  select * into r from public.leave_requests where id = p_leave for update;
  if not found or r.user_id <> me then raise exception 'Leave request not found.'; end if;
  if r.status <> 'approved' then raise exception 'Only approved leave can have a cancellation request.'; end if;
  if r.start_date <= today then
    raise exception 'This leave has already started. Approved leave can only be cancelled in advance — please contact HR for past or in-progress leave.';
  end if;
  if reason is null then raise exception 'Please give a reason for cancelling this leave.'; end if;
  if exists (select 1 from public.leave_cancellation_requests where leave_request_id = p_leave and status = 'pending') then
    raise exception 'A cancellation request for this leave is already waiting for a decision.';
  end if;

  route := coalesce(r.approval_route, public._approval_route(me));
  perform public._require_approver(me, route);
  insert into public.leave_cancellation_requests (leave_request_id, requested_by, request_reason, status, approval_route)
  values (p_leave, me, reason, 'pending', route) returning id into new_id;

  perform public._log_leave(p_leave, me, 'Cancellation requested', r.status::text, r.status::text, reason);
  select full_name into who from public.profiles where id = me;
  perform public._notify_route(me, route, 'approval',
    format('%s asked to cancel approved %s leave (%s to %s).', who, r.type, r.start_date, r.end_date), '/approvals?tab=cancellations');
  perform public._audit('Leave cancellation requested', format('%s — %s %s to %s', who, r.type, r.start_date, r.end_date));
  return new_id;
end $$;

-- Authorised approver decides a cancellation request. Approval cancels the
-- original leave through the trusted path, revokes its absence records,
-- re-opens balance/capacity and re-evaluates conflicts. Nobody decides their own.
create or replace function public.decide_leave_cancellation(p_id uuid, p_decision text, p_note text default '')
returns void
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  cr    public.leave_cancellation_requests;
  r     public.leave_requests;
  route text;
  actor text;
  emp   text;
  note  text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_decision not in ('approved', 'rejected') then raise exception 'Invalid decision.'; end if;
  select * into cr from public.leave_cancellation_requests where id = p_id for update;
  if not found then raise exception 'Cancellation request not found.'; end if;
  if cr.status <> 'pending' then raise exception 'This cancellation request has already been decided.'; end if;
  if cr.requested_by = me then raise exception 'You cannot decide your own cancellation request.'; end if;

  select * into r from public.leave_requests where id = cr.leave_request_id for update;
  if not found then raise exception 'Leave request not found.'; end if;

  route := coalesce(cr.approval_route, r.approval_route, public._approval_route(cr.requested_by));
  if not public.can_decide_request(cr.requested_by, route) then
    if route = 'hr' then
      raise exception 'Cancellations from managers, project managers and leadership are decided by HR.';
    end if;
    raise exception 'Only the employee''s line manager can decide this cancellation.';
  end if;
  if p_decision = 'rejected' and note is null then
    raise exception 'Please add a note so the employee knows why the cancellation was refused.';
  end if;

  update public.leave_cancellation_requests
     set status = p_decision, decided_by = me, decided_at = now(), decision_note = note, updated_at = now()
   where id = p_id;

  select full_name into actor from public.profiles where id = me;
  select full_name into emp   from public.profiles where id = cr.requested_by;

  if p_decision = 'approved' then
    if r.status = 'approved' then
      update public.leave_requests set status = 'cancelled', updated_at = now() where id = r.id;
      perform public._log_leave(r.id, r.user_id, 'Cancellation approved', 'approved', 'cancelled', coalesce(note, cr.request_reason));
      perform public.revoke_leave_time_records(r.id);
    end if;
    perform public._notify(cr.requested_by, 'leave_cancelled',
      format('%s%s approved cancelling your %s leave (%s to %s). Your balance has been restored.', actor,
             case when route = 'hr' then ' (HR)' else '' end, r.type, r.start_date, r.end_date), '/leave?tab=history');
    perform public._audit('Leave cancellation approved', format('%s — %s %s to %s', emp, r.type, r.start_date, r.end_date));
  else
    perform public._log_leave(r.id, r.user_id, 'Cancellation rejected', r.status::text, r.status::text, note);
    perform public._notify(cr.requested_by, 'info',
      format('%s%s declined to cancel your %s leave (%s to %s). It remains approved.%s', actor,
             case when route = 'hr' then ' (HR)' else '' end, r.type, r.start_date, r.end_date,
             case when note is null then '' else ' "' || note || '"' end), '/leave?tab=history');
    perform public._audit('Leave cancellation rejected', format('%s — %s %s to %s', emp, r.type, r.start_date, r.end_date));
  end if;
end $$;

-- =====================================================================
-- 8. Year-accurate (cross-year) leave balances
-- =====================================================================
-- Working days of a leave request that fall within one calendar year. Uses the
-- same org working_days() the stored `days` were computed with, so the yearly
-- parts always sum back to the stored total (no historical totals change).
create or replace function public._leave_days_in_year(p_start date, p_end date, p_half text, p_days numeric, p_year int)
returns numeric
language plpgsql immutable set search_path = '' as $$
declare
  ys date := make_date(p_year, 1, 1);
  ye date := make_date(p_year, 12, 31);
  a  date;
  b  date;
begin
  if p_half is not null and p_half <> 'none' then
    return case when extract(year from p_start)::int = p_year then p_days else 0 end;
  end if;
  a := greatest(p_start, ys);
  b := least(p_end, ye);
  if b < a then return 0; end if;
  return public.working_days(a, b)::numeric;
end $$;

-- Balance without permission check, now charged to each year independently.
create or replace function public._leave_balance(p_user uuid, p_year int)
returns table (type public.leave_type, allocated numeric, used numeric, pending numeric, remaining numeric)
language sql stable security definer set search_path = '' as $$
  select p.type,
         p.days_per_year,
         coalesce(sum(public._leave_days_in_year(l.start_date, l.end_date, l.half, l.days, p_year))
                  filter (where l.status = 'approved'), 0),
         coalesce(sum(public._leave_days_in_year(l.start_date, l.end_date, l.half, l.days, p_year))
                  filter (where l.status = 'pending'), 0),
         case when p.days_per_year is null then null
              else p.days_per_year
                   - coalesce(sum(public._leave_days_in_year(l.start_date, l.end_date, l.half, l.days, p_year))
                              filter (where l.status in ('approved', 'pending')), 0) end
  from public.leave_policies p
  left join public.leave_requests l
         on l.type = p.type and l.user_id = p_user
        and l.status in ('approved', 'pending')
        and extract(year from l.start_date)::int <= p_year
        and extract(year from l.end_date)::int   >= p_year
  group by p.type, p.days_per_year
  order by p.type
$$;

-- Assert a would-be request fits the allowance in EVERY year it touches.
create or replace function public._assert_leave_balance(
  p_user uuid, p_type public.leave_type, p_start date, p_end date, p_half text, p_days numeric, p_exclude uuid)
returns void
language plpgsql stable security definer set search_path = '' as $$
declare
  alloc numeric;
  yr    int;
  used  numeric;
  addl  numeric;
begin
  select days_per_year into alloc from public.leave_policies where type = p_type;
  if alloc is null then return; end if;   -- uncapped leave type
  for yr in select generate_series(extract(year from p_start)::int, extract(year from p_end)::int) loop
    select coalesce(sum(public._leave_days_in_year(l.start_date, l.end_date, l.half, l.days, yr)), 0)
      into used
    from public.leave_requests l
    where l.user_id = p_user and l.type = p_type and l.id is distinct from p_exclude
      and l.status in ('pending', 'approved');
    addl := public._leave_days_in_year(p_start, p_end, p_half, p_days, yr);
    if used + addl > alloc then
      raise exception 'Not enough % leave in %: % day(s) left, % requested for that year.',
        p_type, yr, greatest(alloc - used, 0), addl;
    end if;
  end loop;
end $$;

-- =====================================================================
-- 9. Leave validation / workflow: wire in cross-year + concurrency
-- =====================================================================
create or replace function public.leave_before_write() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  wd int;
  needs_check boolean;
  submitting boolean;
  today date := public.org_today();
begin
  new.updated_at := now();
  submitting := new.status = 'pending' and (tg_op = 'INSERT' or old.status is distinct from 'pending');

  if auth.uid() is not null then
    if new.end_date < new.start_date then
      raise exception 'The Last Day cannot be earlier than the First Day.';
    end if;
    if (tg_op = 'INSERT' or submitting
        or (old.start_date, old.end_date) is distinct from (new.start_date, new.end_date))
       and new.status in ('draft', 'pending')
       and new.start_date < today then
      raise exception 'Leave cannot start in the past. The earliest First Day is today (%).', today;
    end if;
    if submitting and coalesce(btrim(new.reason), '') = '' then
      raise exception 'Please enter a reason for your leave.';
    end if;
  end if;

  if submitting then
    new.approval_route := public._approval_route(new.user_id);
    if auth.uid() is not null then
      perform public._require_approver(new.user_id, new.approval_route);
    end if;
    new.submitted_at      := case when tg_op = 'UPDATE' then coalesce(old.submitted_at, now()) else now() end;
    new.last_submitted_at := now();
    new.decided_by := null; new.decided_at := null; new.decision_note := null;
  elsif tg_op = 'UPDATE' then
    new.approval_route    := old.approval_route;
    new.submitted_at      := old.submitted_at;
    new.last_submitted_at := old.last_submitted_at;
  else
    new.approval_route := null; new.submitted_at := null; new.last_submitted_at := null;
  end if;

  if tg_op = 'INSERT'
     or (old.start_date, old.end_date, old.half) is distinct from (new.start_date, new.end_date, new.half) then
    wd := public.working_days(new.start_date, new.end_date);
    if new.half <> 'none' then
      if new.start_date <> new.end_date then raise exception 'Half-day leave must be a single day.'; end if;
      new.days := case when wd > 0 then 0.5 else 0 end;
    else
      new.days := wd;
    end if;
    if new.days = 0 then
      raise exception 'These dates contain no working days (weekends and holidays only).';
    end if;
  else
    new.days := old.days;
  end if;

  needs_check := new.status = 'pending'
    and (tg_op = 'INSERT' or old.status is distinct from 'pending'
         or old.start_date <> new.start_date or old.end_date <> new.end_date or old.type <> new.type);
  if needs_check then
    -- serialise balance maths per (employee, leave type) to stop double-spend
    perform pg_advisory_xact_lock(hashtextextended(new.user_id::text || ':' || new.type::text, 0));
    if exists (select 1 from public.leave_requests l
               where l.user_id = new.user_id and l.id <> new.id
                 and l.status in ('pending','approved')
                 and l.start_date <= new.end_date and l.end_date >= new.start_date
                 and not (l.half <> 'none' and new.half <> 'none'
                          and l.start_date = new.start_date and l.end_date = new.end_date
                          and l.half <> new.half)) then
      raise exception 'This overlaps another pending or approved leave request.';
    end if;
    perform public._assert_leave_balance(new.user_id, new.type, new.start_date, new.end_date, new.half, new.days, new.id);
  end if;
  return new;
end $$;

-- decide_leave: on approval, re-check balance (do not trust the displayed value),
-- then synchronise the absence records. Routing is unchanged from 0005.
create or replace function public.decide_leave(p_id uuid, p_decision text, p_note text default '')
returns void
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  r     public.leave_requests;
  route text;
  actor text;
  emp   text;
  label text;
  note  text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_decision not in ('approved','rejected','changes') then raise exception 'Invalid decision.'; end if;
  select * into r from public.leave_requests where id = p_id for update;
  if not found then raise exception 'Leave request not found.'; end if;
  if r.user_id = me then raise exception 'You cannot decide your own leave request.'; end if;
  route := coalesce(r.approval_route, public._approval_route(r.user_id));
  if not public.can_decide_request(r.user_id, route) then
    if route = 'hr' then
      raise exception 'Leave requests from managers, project managers and leadership are decided by HR.';
    end if;
    raise exception 'Only the employee''s line manager can decide this leave request.';
  end if;
  if r.status <> 'pending' then raise exception 'This request is no longer pending.'; end if;
  if p_decision <> 'approved' and note is null then
    raise exception 'Please add a note so the employee knows why.';
  end if;

  if p_decision = 'approved' then
    perform pg_advisory_xact_lock(hashtextextended(r.user_id::text || ':' || r.type::text, 0));
    perform public._assert_leave_balance(r.user_id, r.type, r.start_date, r.end_date, r.half, r.days, r.id);
  end if;

  update public.leave_requests
     set status = p_decision::public.leave_status, decided_by = me, decided_at = now(), decision_note = note
   where id = p_id;

  label := case p_decision when 'approved' then 'Approved' when 'rejected' then 'Rejected' else 'Changes requested' end;
  perform public._log_leave(p_id, r.user_id, label, 'pending', p_decision, coalesce(note, ''));

  -- keep the absence records in step with the decision
  if p_decision = 'approved' then
    perform public.sync_leave_time_records(p_id, false);
  else
    perform public.revoke_leave_time_records(p_id);
  end if;

  select full_name into actor from public.profiles where id = me;
  select full_name into emp   from public.profiles where id = r.user_id;
  perform public._notify(r.user_id,
    case p_decision when 'approved' then 'leave_approved' when 'rejected' then 'leave_rejected' else 'changes' end,
    format('%s%s %s your %s leave (%s to %s).%s', actor, case when route = 'hr' then ' (HR)' else '' end,
           case p_decision when 'approved' then 'approved' when 'rejected' then 'rejected' else 'requested changes on' end,
           r.type, r.start_date, r.end_date,
           case when note is null then '' else ' "' || note || '"' end),
    case when p_decision = 'changes' then '/leave?edit=' || p_id else '/leave?tab=history' end);
  perform public._audit('Leave ' || lower(label), format('%s — %s %s to %s', emp, r.type, r.start_date, r.end_date));
end $$;

-- =====================================================================
-- 10. Timesheet entry rules + submission: backdating + conflict guard
-- =====================================================================
create or replace function public.time_entry_daily_rules() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  s      public.daily_timesheets;
  today  date := public.org_today();
  others int;
  sch    public.work_schedule;
  lr     record;
begin
  if public._ts_internal() or auth.uid() is null then
    return coalesce(new, old);
  end if;

  if tg_op = 'DELETE' then
    select * into s from public.daily_timesheets
     where user_id = old.user_id and work_date = old.work_date for update;
    if found then
      if s.status in ('approved', 'rejected')
         or (s.status = 'submitted' and (s.reviewed_at is not null or now() >= s.edit_until))
         or (s.status = 'draft' and not public.timesheet_date_open(old.user_id, old.work_date)) then
        raise exception 'This timesheet can no longer be changed.';
      end if;
      if s.status = 'submitted' then
        select count(*) into others from public.time_entries
         where user_id = old.user_id and work_date = old.work_date and id <> old.id;
        if others = 0 then
          raise exception 'A submitted timesheet must keep at least one entry. Edit the entry instead of deleting it.';
        end if;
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

  -- Conflict guard: you cannot ADD or MOVE work into a session you have
  -- approved leave for. Non-overlapping work (e.g. afternoon work on a morning
  -- half-day) is allowed. Resolving existing conflicts uses the dedicated
  -- cancellation / correction workflow — ordinary employees never unlock here.
  for lr in
    select leave_session from public.leave_time_records
    where user_id = new.user_id and work_date = new.work_date and status = 'active'
  loop
    sch := public.get_employee_work_schedule(new.user_id, new.work_date);
    if public._entry_hits_leave(
         (extract(epoch from new.start_time) / 60)::int,
         (extract(epoch from new.end_time) / 60)::int,
         lr.leave_session, sch) then
      raise exception 'You have approved % leave on %. This time overlaps that leave. Request a leave cancellation first, or log only the hours outside your leave.',
        case lr.leave_session when 'AM' then 'morning' when 'PM' then 'afternoon' else 'full-day' end, new.work_date;
    end if;
  end loop;

  select * into s from public.daily_timesheets
   where user_id = new.user_id and work_date = new.work_date for update;

  if not found then
    if not public.timesheet_date_open(new.user_id, new.work_date) then
      raise exception 'Time can only be logged for today, or a recent working day your organisation allows for backdating. % is not available.', new.work_date;
    end if;
    insert into public.daily_timesheets(user_id, work_date) values (new.user_id, new.work_date)
      on conflict (user_id, work_date) do nothing;
    select * into s from public.daily_timesheets
     where user_id = new.user_id and work_date = new.work_date for update;
  end if;

  if s.status = 'draft' then
    if not public.timesheet_date_open(new.user_id, new.work_date) then
      raise exception 'Time can only be logged for today, or a recent working day your organisation allows for backdating. % is not available.', new.work_date;
    end if;
  elsif s.status = 'changes' then
    null;
  elsif s.status = 'submitted' then
    if s.reviewed_at is not null then
      raise exception 'This timesheet has already been reviewed, so it can no longer be edited.';
    end if;
    if now() >= s.edit_until then
      raise exception 'The 30-minute editing period for this timesheet has ended.';
    end if;
  else
    raise exception 'This timesheet has already been reviewed and can no longer be changed.';
  end if;

  new.status := case s.status when 'draft' then 'draft' when 'changes' then 'changes' else 'submitted' end::public.entry_status;
  new.submitted_at := case when s.status = 'submitted' then s.submitted_at
                           when tg_op = 'UPDATE' then old.submitted_at else null end;
  if tg_op = 'UPDATE' then new.review_note := old.review_note; else new.review_note := null; end if;
  return new;
end $$;

-- submit_timesheet_day: a draft may now be submitted for today OR a permitted
-- backdated day (within policy). Everything else is unchanged from 0005.
create or replace function public.submit_timesheet_day(p_date date default null) returns int
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  today date := public.org_today();
  d     date := coalesce(p_date, public.org_today());
  s     public.daily_timesheets;
  n     int;
  who   text;
  role_ public.app_role;
  route text;
  resub boolean;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not exists (select 1 from public.profiles where id = me and tracks_time) then
    raise exception 'Time tracking is not switched on for your account.';
  end if;

  select * into s from public.daily_timesheets where user_id = me and work_date = d for update;
  if not found then raise exception 'There are no entries to submit for %.', d; end if;

  if s.status = 'draft' then
    if not public.timesheet_date_open(me, d) then
      raise exception 'The timesheet for % is outside the backdating window and can no longer be submitted.', d;
    end if;
    resub := false;
  elsif s.status = 'changes' then
    resub := true;
  elsif s.status = 'submitted' then
    raise exception 'The timesheet for % has already been submitted. Each day can only be submitted once.', d;
  else
    raise exception 'The timesheet for % has already been reviewed.', d;
  end if;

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
-- 11. Team clash preview + availability (authorisation enforced)
-- =====================================================================
-- Minimal information for an employee assessing a clash: names, dates, half and
-- status of same-team colleagues' overlapping leave. No reasons, no medical info.
create or replace function public.team_leave_clash(p_start date, p_end date, p_half text default 'none')
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  me_mgr uuid;
  res    jsonb;
begin
  if auth.uid() is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_end < p_start then return jsonb_build_object('affected', 0, 'approved', 0, 'pending', 0, 'members', '[]'::jsonb); end if;
  if p_end - p_start > 400 then raise exception 'Date range is too long.'; end if;
  select manager_id into me_mgr from public.profiles where id = auth.uid();

  with team as (
    select p.id, p.full_name from public.profiles p
    where p.active and p.id <> auth.uid()
      and p.manager_id is not distinct from me_mgr and me_mgr is not null
  ),
  ov as (
    select t.full_name, l.status, l.start_date, l.end_date, l.half
    from team t
    join public.leave_requests l on l.user_id = t.id
     and l.status in ('pending', 'approved')
     and l.start_date <= p_end and l.end_date >= p_start
     -- opposite half-days on the same single day do not clash
     and not (p_half <> 'none' and l.half <> 'none'
              and l.start_date = p_start and l.end_date = p_end and p_start = p_end and l.half <> p_half)
  )
  select jsonb_build_object(
    'affected', count(distinct full_name),
    'approved', count(*) filter (where status = 'approved'),
    'pending',  count(*) filter (where status = 'pending'),
    'members',  coalesce(jsonb_agg(jsonb_build_object(
                   'name', full_name, 'status', status, 'start_date', start_date, 'end_date', end_date,
                   'half', case when half = 'none' then null else half end) order by start_date), '[]'::jsonb)
  ) into res from ov;
  return coalesce(res, jsonb_build_object('affected', 0, 'approved', 0, 'pending', 0, 'members', '[]'::jsonb));
end $$;

-- Schedule-aware availability for a date, scoped to who the caller may see:
--   HR / leadership / admin -> everyone active
--   line manager            -> their direct reports
--   everyone                -> themselves
create or replace function public.team_availability(p_date date)
returns table (
  user_id uuid, working_minutes int, leave_minutes int, available_minutes int,
  full_leave boolean, am_leave boolean, pm_leave boolean,
  holiday boolean, non_working boolean, pending_leave boolean, open_conflict boolean
)
language plpgsql stable security definer set search_path = '' as $$
declare
  me       uuid := auth.uid();
  sees_all boolean := public.is_role('hr', 'leadership', 'admin');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  return query
  select p.id,
         public.employee_working_minutes(p.id, p_date),
         public.employee_leave_minutes(p.id, p_date),
         public.employee_available_minutes(p.id, p_date),
         exists (select 1 from public.leave_time_records r where r.user_id = p.id and r.work_date = p_date and r.status = 'active' and r.leave_session = 'full'),
         exists (select 1 from public.leave_time_records r where r.user_id = p.id and r.work_date = p_date and r.status = 'active' and r.leave_session = 'AM'),
         exists (select 1 from public.leave_time_records r where r.user_id = p.id and r.work_date = p_date and r.status = 'active' and r.leave_session = 'PM'),
         exists (select 1 from public.holidays h where h.holiday_date = p_date),
         not (extract(isodow from p_date)::smallint = any ((public.get_employee_work_schedule(p.id, p_date)).work_days)),
         exists (select 1 from public.leave_requests l where l.user_id = p.id and l.status = 'pending' and l.start_date <= p_date and l.end_date >= p_date),
         exists (select 1 from public.time_leave_conflicts c where c.user_id = p.id and c.work_date = p_date and c.status = 'open')
  from public.profiles p
  where p.active and (
        sees_all
     or p.id = me
     or p.manager_id = me)
  order by p.full_name;
end $$;

-- =====================================================================
-- 12. Row Level Security + privileges for the new tables
-- =====================================================================
alter table public.employee_work_schedules     enable row level security;
alter table public.leave_time_records          enable row level security;
alter table public.time_leave_conflicts        enable row level security;
alter table public.time_leave_conflict_entries enable row level security;
alter table public.leave_cancellation_requests enable row level security;

-- employee_work_schedules: a person reads their own; managers their reports; HR/admin/leadership all.
drop policy if exists ews_read on public.employee_work_schedules;
create policy ews_read on public.employee_work_schedules for select to authenticated
  using (public.is_member() and (
         user_id = auth.uid() or public.manages(user_id) or public.is_role('hr', 'admin', 'leadership')));

-- leave_time_records: owner, their manager, HR/leadership/admin (admin only for people with no active manager).
drop policy if exists ltr_read on public.leave_time_records;
create policy ltr_read on public.leave_time_records for select to authenticated
  using (public.is_member() and (
         user_id = auth.uid() or public.manages(user_id) or public.is_role('hr', 'leadership')
      or (public.is_role('admin') and public._leave_manager(user_id) is null)));

-- conflicts: same visibility as the owner's requests.
drop policy if exists tlc_read on public.time_leave_conflicts;
create policy tlc_read on public.time_leave_conflicts for select to authenticated
  using (public.is_member() and (
         user_id = auth.uid() or public.manages(user_id) or public.is_role('hr', 'leadership')
      or (public.is_role('admin') and public._leave_manager(user_id) is null)));
drop policy if exists tlce_read on public.time_leave_conflict_entries;
create policy tlce_read on public.time_leave_conflict_entries for select to authenticated
  using (exists (select 1 from public.time_leave_conflicts c where c.id = conflict_id));

-- cancellation requests: owner, their manager, HR (and admin for orphan employees).
drop policy if exists lcr_read on public.leave_cancellation_requests;
create policy lcr_read on public.leave_cancellation_requests for select to authenticated
  using (public.is_member() and (
         requested_by = auth.uid() or public.manages(requested_by) or public.is_role('hr', 'leadership')
      or (public.is_role('admin') and public._leave_manager(requested_by) is null)));

-- No insert/update/delete policies: only the SECURITY DEFINER functions write these tables.
revoke all on public.employee_work_schedules, public.leave_time_records,
               public.time_leave_conflicts, public.time_leave_conflict_entries,
               public.leave_cancellation_requests
  from anon, authenticated;
grant select on public.employee_work_schedules, public.leave_time_records,
               public.time_leave_conflicts, public.time_leave_conflict_entries,
               public.leave_cancellation_requests
  to authenticated;

-- =====================================================================
-- 13. Authorised management of employee schedule overrides (HR / admin)
-- =====================================================================
create or replace function public.set_employee_schedule(
  p_user uuid, p_effective_from date, p_work_days smallint[],
  p_day_start int, p_break_start int, p_break_end int, p_day_end int, p_note text default '')
returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  me     uuid := auth.uid();
  new_id uuid;
  who    text;
begin
  if me is null or not public.is_role('hr', 'admin') then
    raise exception 'Only HR or an administrator can change working schedules.';
  end if;
  if not exists (select 1 from public.profiles where id = p_user and active) then
    raise exception 'Employee not found or inactive.';
  end if;
  insert into public.employee_work_schedules
    (user_id, effective_from, work_days, day_start_min, break_start_min, break_end_min, day_end_min, note, created_by)
  values (p_user, p_effective_from, p_work_days, p_day_start, p_break_start, p_break_end, p_day_end, coalesce(btrim(p_note), ''), me)
  on conflict (user_id, effective_from) do update
    set work_days = excluded.work_days, day_start_min = excluded.day_start_min,
        break_start_min = excluded.break_start_min, break_end_min = excluded.break_end_min,
        day_end_min = excluded.day_end_min, note = excluded.note, created_by = me, updated_at = now()
  returning id into new_id;

  select full_name into who from public.profiles where id = p_user;
  perform public._audit('Employee schedule set', format('%s — from %s', who, p_effective_from));
  if p_user <> me then
    perform public._notify(p_user, 'info', format('Your working schedule was updated, effective %s.', p_effective_from), '/timesheet');
  end if;
  return new_id;
end $$;

create or replace function public.clear_employee_schedule(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me  uuid := auth.uid();
  rec public.employee_work_schedules;
  who text;
begin
  if me is null or not public.is_role('hr', 'admin') then
    raise exception 'Only HR or an administrator can change working schedules.';
  end if;
  select * into rec from public.employee_work_schedules where id = p_id;
  if not found then raise exception 'Schedule override not found.'; end if;
  delete from public.employee_work_schedules where id = p_id;
  select full_name into who from public.profiles where id = rec.user_id;
  perform public._audit('Employee schedule removed', format('%s — from %s', who, rec.effective_from));
end $$;

-- =====================================================================
-- 14. org_settings validation (schedule + backdating), before write
-- =====================================================================
create or replace function public.org_settings_before_write() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  new.work_days := (select array_agg(distinct x order by x) from unnest(new.work_days) x where x between 1 and 7);
  if new.work_days is null or array_length(new.work_days, 1) is null then
    raise exception 'Choose at least one working day of the week.';
  end if;
  if not (new.day_start_min <= new.break_start_min and new.break_start_min <= new.break_end_min
          and new.break_end_min <= new.day_end_min and new.day_end_min > new.day_start_min) then
    raise exception 'Working hours must read start ≤ break start ≤ break end ≤ day end.';
  end if;
  if (new.break_end_min - new.break_start_min) >= (new.day_end_min - new.day_start_min) then
    raise exception 'The break cannot be as long as the whole working day.';
  end if;
  if new.timesheet_backdate_days < 0 or new.timesheet_backdate_days > 30 then
    raise exception 'Backdating must be between 0 and 30 working days.';
  end if;
  return new;
end $$;

drop trigger if exists org_settings_validate on public.org_settings;
create trigger org_settings_validate before update on public.org_settings
  for each row execute function public.org_settings_before_write();

-- =====================================================================
-- 15. Historical back-fill of absence records for existing approved leave
-- =====================================================================
-- Idempotent: sync_leave_time_records upserts. Records are flagged as historical
-- estimates because the past schedule cannot be reconstructed exactly. This also
-- records conflicts with pre-existing work (existing work is never changed).
do $$
declare r record;
begin
  for r in select id from public.leave_requests where status = 'approved' order by start_date loop
    perform public.sync_leave_time_records(r.id, true);
  end loop;
end $$;

-- =====================================================================
-- 16. Indexes for the new queries
-- =====================================================================
create index if not exists leave_requests_year_idx on public.leave_requests(user_id, type, start_date, end_date) where status in ('pending', 'approved');

-- =====================================================================
-- 17. Function privileges
-- =====================================================================
-- Internal helpers stay private.
revoke execute on function
  public.employee_session_minutes(public.work_schedule, text),
  public._entry_hits_leave(int, int, text, public.work_schedule),
  public._detect_leave_conflicts(uuid),
  public._leave_days_in_year(date, date, text, numeric, int),
  public._assert_leave_balance(uuid, public.leave_type, date, date, text, numeric, uuid),
  public.sync_leave_time_records(uuid, boolean),
  public.revoke_leave_time_records(uuid),
  public.org_settings_before_write(),
  public.get_employee_work_schedule(uuid, date)
from anon, authenticated, public;

-- Functions the app may call.
grant execute on function
  public.is_work_day(uuid, date),
  public.employee_working_minutes(uuid, date),
  public.employee_working_minutes_between(uuid, date, date),
  public.employee_leave_minutes(uuid, date),
  public.employee_available_minutes(uuid, date),
  public.my_work_schedule(date),
  public.timesheet_date_open(uuid, date),
  public.request_leave_cancellation(uuid, text),
  public.decide_leave_cancellation(uuid, text, text),
  public.resolve_time_leave_conflict(uuid, text, text),
  public.leave_sync_report(),
  public.team_leave_clash(date, date, text),
  public.team_availability(date),
  public.set_employee_schedule(uuid, date, smallint[], int, int, int, int, text),
  public.clear_employee_schedule(uuid)
to authenticated;

commit;

-- Ask the Supabase API to pick up the new tables and functions straight away.
notify pgrst, 'reload schema';
