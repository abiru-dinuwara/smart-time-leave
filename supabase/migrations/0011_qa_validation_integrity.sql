-- =====================================================================
-- 0011 — QA, Validation and Business Logic Hardening (UPDATE 0011)
--
-- PREREQUISITES
--   * 0001 … 0010 applied. This file STOPS, changing nothing, if 0010 is
--     missing or if 0011 has already been applied.
--   * Take a backup and run the read-only preflight first
--     (supabase/tests/verify_0011_supabase.sql, section "before").
--
-- One transaction: it either all applies or nothing changes.
-- Never edits 0001–0010. Every function below is rebuilt from its LATEST
-- effective definition (0010) so no earlier improvement is lost.
--
-- WHAT IS UNCHANGED (non-negotiable)
--   * The eight roles, the retired Leadership role, the approval hierarchy
--     (Employee/Team Leader/PM -> Manager; Manager/HR -> CHRO; CHRO -> CEO;
--     CEO and System Administrator: no personal workflow, no approver).
--   * System Administrator authority and provisioning; no account is promoted.
--   * The 30-minute timesheet and pending-leave editing windows, request
--     changes / resubmission, non-destructive cancellation, no deletion of
--     leave, immutable approval history and audit log.
--   * Leave entitlement is still counted in DAYS (full day = 1, half = 0.5).
--
-- WHAT CHANGES (see docs/UPDATE-0011.md and docs/UPDATE-0011-QA-REGISTER.md)
--   1. Leave days follow the employee's EFFECTIVE working schedule + holidays
--      (was: Monday–Friday for everyone). Zero-minute half-day sessions are
--      refused.                                           BUG-LV-01/02/07
--   2. Approved leave consumption is SNAPSHOTTED per calendar year
--      (public.leave_consumption) and no longer changes when holidays or
--      schedules change later. Existing approved leave is back-filled from the
--      stored day totals; uncertain cross-year splits are flagged.  BUG-LV-03
--   3. Leave and daily timesheets carry a server-generated REVISION. Approve /
--      reject / request changes require the reviewed revision; the old
--      optional-check RPC signatures are DROPPED.        APR-01/02, BUG-TS-02
--   4. Leave approval re-validates working days, overlap and balance.  APR-06
--   5. Timesheet approval is refused while logged work overlaps approved leave
--      (unless the conflict was explicitly accepted). "Corrected"/"other"
--      conflict resolutions are verified against the actual records.
--                                                         BUG-TS-03/04
--   6. One per-employee work/leave lock serialises entry edits, submission,
--      timesheet decisions, leave sync and conflict resolution; editing
--      deadlines use the real clock after the lock.      BUG-TS-09/10
--   7. tracks_time, text lengths and break limits are enforced in the
--      database (staged CHECK constraints — never on legacy rows that would
--      fail; those are reported instead).                 BUG-TS-05/06, SEC-05
--   8. team_leave_clash counts people by id; availability treats AM + PM as a
--      full day; org_overview separates full and partial absence; project
--      hours are scoped to legitimate viewers.  BUG-LV-08, BUG-DB-*, PRJ-07
--   9. Settings: organisation name and time zone validated; employee
--      schedules cannot be given to the CEO / System Administrator; applied
--      historical schedule overrides cannot be deleted.   BUG-FM-03, BUG-ST-*
--  10. Read-only helper RPCs for previews and impact warnings (leave preview,
--      policy / holiday / schedule impact, account-change impact, exact email
--      lookup, own approver) and an operator reconciliation report.
--  11. Schedule/leave-minute helpers can no longer be called for arbitrary
--      colleagues (privacy).                                         EXTRA-003
-- =====================================================================

begin;

-- =====================================================================
-- 0. Pre-flight
-- =====================================================================
do $pre$
begin
  if to_regprocedure('public.leave_request_editable(uuid)') is null
     or to_regprocedure('public.operator_provision_admin(text,text,boolean,text)') is null then
    raise exception 'UPDATE 0011 STOPPED — nothing was changed. Apply 0010_restore_admin_and_leave_editing.sql first.';
  end if;
  if to_regclass('public.leave_consumption') is not null then
    raise exception 'UPDATE 0011 STOPPED — nothing was changed. 0011 has already been applied to this database.';
  end if;
end $pre$;

-- =====================================================================
-- 1. Shared helpers
-- =====================================================================

-- Text rule with a readable message. Never truncates.
create or replace function public._check_text(p_label text, p_value text, p_max int, p_required boolean default false)
returns void language plpgsql immutable set search_path = '' as $$
begin
  if p_required and coalesce(btrim(p_value), '') = '' then
    raise exception '% is required.', p_label;
  end if;
  if p_value is not null and char_length(p_value) > p_max then
    raise exception '% must be % characters or fewer (% entered). Nothing was saved.', p_label, p_max, char_length(p_value);
  end if;
end $$;
revoke all on function public._check_text(text, text, int, boolean) from public, anon;
-- used by invoker-rights validation triggers (holidays, profiles, projects, policies); it only raises
grant execute on function public._check_text(text, text, int, boolean) to authenticated;

-- Per-employee work/leave lock (BUG-TS-10). Lock order everywhere:
--   profiles (FOR SHARE) -> leave row -> leave advisory locks -> this lock -> daily_timesheets row.
create or replace function public._lock_worktime(p_user uuid)
returns void language sql volatile set search_path = '' as $$
  select pg_advisory_xact_lock(hashtextextended('stl:worktime:' || p_user::text, 0))
$$;
revoke all on function public._lock_worktime(uuid) from public;

-- Who may see another person's schedule-derived figures: themselves, their
-- assigned approver, HR / CHRO / CEO, or a trusted operator (no JWT).
create or replace function public._can_view_person(p_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select auth.uid() is null
      or p_user = auth.uid()
      or public.manages(p_user)
      or public.is_role('hr', 'chro', 'ceo')
$$;
revoke all on function public._can_view_person(uuid) from public;

-- =====================================================================
-- 2. New columns: revisions (APR-01/02, BUG-TS-02)
-- =====================================================================
alter table public.leave_requests   add column revision integer not null default 1;
alter table public.daily_timesheets add column revision integer not null default 1;
alter table public.leave_requests   add constraint leave_requests_revision_chk   check (revision >= 1);
alter table public.daily_timesheets add constraint daily_timesheets_revision_chk check (revision >= 1);

-- =====================================================================
-- 3. Schedule-aware leave calculation (BUG-LV-01/02/07)
-- =====================================================================

-- Minutes of the requested session on one date (0 when it is not a working day).
create or replace function public._leave_session_minutes(p_user uuid, p_date date, p_half text)
returns integer language plpgsql stable security definer set search_path = '' as $$
declare s public.work_schedule;
begin
  if not public.is_work_day(p_user, p_date) then return 0; end if;
  s := public.get_employee_work_schedule(p_user, p_date);
  return public.employee_session_minutes(s, case when coalesce(p_half, 'none') = 'none' then 'full' else p_half end);
end $$;
revoke all on function public._leave_session_minutes(uuid, date, text) from public;

-- Entitlement days a request consumes for this employee, optionally limited to
-- one calendar year. A full scheduled working day = 1; a half-day session with
-- scheduled minutes = 0.5; non-working days, holidays and empty sessions = 0.
create or replace function public.employee_leave_days(p_user uuid, p_start date, p_end date, p_half text default 'none', p_year int default null)
returns numeric language plpgsql stable security definer set search_path = '' as $$
declare
  a date := p_start;
  b date := p_end;
  d date;
  n int := 0;
begin
  if p_start is null or p_end is null or p_end < p_start then return 0; end if;
  if p_end - p_start > 400 then raise exception 'Leave period is too long.'; end if;
  if coalesce(p_half, 'none') <> 'none' then
    if p_start <> p_end then raise exception 'Half-day leave must be a single day.'; end if;
    if p_year is not null and extract(year from p_start)::int <> p_year then return 0; end if;
    return case when public._leave_session_minutes(p_user, p_start, p_half) > 0 then 0.5 else 0 end;
  end if;
  if p_year is not null then
    a := greatest(a, make_date(p_year, 1, 1));
    b := least(b, make_date(p_year, 12, 31));
    if b < a then return 0; end if;
  end if;
  d := a;
  while d <= b loop
    if public.is_work_day(p_user, d) then n := n + 1; end if;
    d := d + 1;
  end loop;
  return n;
end $$;
revoke all on function public.employee_leave_days(uuid, date, date, text, int) from public;

-- Scheduled absence minutes a request covers, optionally for one year.
create or replace function public._leave_minutes_for(p_user uuid, p_start date, p_end date, p_half text, p_year int default null)
returns integer language plpgsql stable security definer set search_path = '' as $$
declare d date; total int := 0;
begin
  d := p_start;
  while d <= p_end loop
    if p_year is null or extract(year from d)::int = p_year then
      total := total + public._leave_session_minutes(p_user, d, p_half);
    end if;
    d := d + 1;
  end loop;
  return total;
end $$;
revoke all on function public._leave_minutes_for(uuid, date, date, text, int) from public;

-- =====================================================================
-- 4. Approved-leave consumption snapshots (BUG-LV-03)
-- =====================================================================
create table public.leave_consumption (
  id               uuid primary key default gen_random_uuid(),
  leave_request_id uuid not null references public.leave_requests(id) on delete cascade,
  user_id          uuid not null references public.profiles(id) on delete cascade,
  leave_type       public.leave_type not null,
  year             int  not null check (year between 1900 and 2300),
  days             numeric(5,1) not null check (days >= 0),
  leave_minutes    int check (leave_minutes is null or leave_minutes >= 0),
  -- approval_snapshot      : calculated with the employee's schedule at approval (0011+)
  -- legacy_single_year     : back-filled from the stored day total (trustworthy)
  -- legacy_split           : cross-year legacy request, Mon–Fri split matches the stored total
  -- legacy_split_uncertain : cross-year legacy request whose split could not be reconciled
  basis            text not null check (basis in ('approval_snapshot', 'legacy_single_year', 'legacy_split', 'legacy_split_uncertain', 'operator_correction')),
  status           text not null default 'active' check (status in ('active', 'released')),
  note             text not null default '',
  created_at       timestamptz not null default now(),
  released_at      timestamptz,
  unique (leave_request_id, year)
);
create index leave_consumption_user_idx on public.leave_consumption (user_id, leave_type, year) where status = 'active';
alter table public.leave_consumption enable row level security;
revoke all on public.leave_consumption from anon, authenticated;
grant select on public.leave_consumption to authenticated;
create policy lcons_read on public.leave_consumption for select to authenticated using (
  public.is_member() and (user_id = auth.uid() or public.manages(user_id) or public.is_role('hr', 'chro', 'ceo')));

-- Snapshots are historical records: only release / explicit audited correction.
create or replace function public.leave_consumption_guard()
returns trigger language plpgsql set search_path = '' as $$
begin
  if coalesce(current_setting('app.consumption_correction', true), '') = 'on' then
    return coalesce(new, old);
  end if;
  if tg_op = 'DELETE' then
    raise exception 'Approved leave consumption records are permanent.';
  end if;
  if (new.leave_request_id, new.user_id, new.leave_type, new.year, new.days, new.leave_minutes, new.basis, new.created_at)
     is distinct from (old.leave_request_id, old.user_id, old.leave_type, old.year, old.days, old.leave_minutes, old.basis, old.created_at) then
    raise exception 'Approved leave consumption cannot be edited. Use public.operator_correct_leave_consumption() for an audited correction.';
  end if;
  return new;
end $$;
create trigger leave_consumption_guard before update or delete on public.leave_consumption
  for each row execute function public.leave_consumption_guard();

create or replace function public._snapshot_leave_consumption(p_leave uuid)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  r   public.leave_requests;
  yr  int;
  dd  numeric;
  mm  int;
  n   int := 0;
begin
  select * into r from public.leave_requests where id = p_leave;
  if not found or r.status <> 'approved' then return 0; end if;
  if exists (select 1 from public.leave_consumption where leave_request_id = p_leave and status = 'active') then return 0; end if;
  perform set_config('app.consumption_correction', 'on', true);
  for yr in select generate_series(extract(year from r.start_date)::int, extract(year from r.end_date)::int) loop
    dd := public.employee_leave_days(r.user_id, r.start_date, r.end_date, r.half, yr);
    mm := public._leave_minutes_for(r.user_id, r.start_date, r.end_date, r.half, yr);
    if dd > 0 or mm > 0 then
      insert into public.leave_consumption (leave_request_id, user_id, leave_type, year, days, leave_minutes, basis, note)
      values (r.id, r.user_id, r.type, yr, dd, mm, 'approval_snapshot',
              case when (public.get_employee_work_schedule(r.user_id, r.start_date)).is_override
                   then 'employee schedule override' else 'organisation default schedule' end)
      on conflict (leave_request_id, year) do update
        set days = excluded.days, leave_minutes = excluded.leave_minutes, basis = excluded.basis,
            note = excluded.note, status = 'active', released_at = null;
      n := n + 1;
    end if;
  end loop;
  perform set_config('app.consumption_correction', 'off', true);
  return n;
end $$;
revoke all on function public._snapshot_leave_consumption(uuid) from public;

create or replace function public.leave_consumption_after()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'approved' and (tg_op = 'INSERT' or old.status is distinct from 'approved') then
    perform public._snapshot_leave_consumption(new.id);
  elsif tg_op = 'UPDATE' and old.status = 'approved' and new.status <> 'approved' then
    update public.leave_consumption set status = 'released', released_at = now()
     where leave_request_id = new.id and status = 'active';
  end if;
  return null;
end $$;
create trigger leave_zz_consumption after insert or update of status on public.leave_requests
  for each row execute function public.leave_consumption_after();

-- Back-fill existing approved leave. Never re-derives a total: the stored
-- leave_requests.days (what was approved) is the authority. Cross-year legacy
-- requests use the 0007 calendar split; when that split does not add up to the
-- stored total the rows are flagged 'legacy_split_uncertain' for review.
insert into public.leave_consumption (leave_request_id, user_id, leave_type, year, days, leave_minutes, basis, note)
select l.id, l.user_id, l.type, extract(year from l.start_date)::int, l.days,
       (select sum(t.leave_minutes)::int from public.leave_time_records t where t.leave_request_id = l.id and t.status = 'active'),
       'legacy_single_year', 'Back-filled by UPDATE 0011 from the approved day total'
from public.leave_requests l
where l.status = 'approved' and extract(year from l.start_date) = extract(year from l.end_date);

insert into public.leave_consumption (leave_request_id, user_id, leave_type, year, days, leave_minutes, basis, note)
select x.id, x.user_id, x.type, x.yr, x.split,
       (select sum(t.leave_minutes)::int from public.leave_time_records t
         where t.leave_request_id = x.id and t.status = 'active' and extract(year from t.work_date)::int = x.yr),
       case when x.split_total = x.days then 'legacy_split' else 'legacy_split_uncertain' end,
       case when x.split_total = x.days then 'Back-filled by UPDATE 0011 (calendar split matches the approved total)'
            else format('Back-filled by UPDATE 0011: calendar split totals %s day(s) but %s day(s) were approved — review', x.split_total, x.days) end
from (
  select l.id, l.user_id, l.type, l.days, g.yr,
         public._leave_days_in_year(l.start_date, l.end_date, l.half, l.days, g.yr) as split,
         sum(public._leave_days_in_year(l.start_date, l.end_date, l.half, l.days, g.yr)) over (partition by l.id) as split_total
  from public.leave_requests l
  cross join lateral generate_series(extract(year from l.start_date)::int, extract(year from l.end_date)::int) as g(yr)
  where l.status = 'approved' and extract(year from l.start_date) <> extract(year from l.end_date)
) x;

-- Explicit, audited correction of a snapshot (trusted operator only).
create or replace function public.operator_correct_leave_consumption(p_leave uuid, p_year int, p_days numeric, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare r public.leave_requests; old_days numeric;
begin
  if auth.uid() is not null then
    raise exception 'operator_correct_leave_consumption is for a trusted database operator only.';
  end if;
  if coalesce(btrim(p_reason), '') = '' then raise exception 'Give the reason for this correction.'; end if;
  if p_days is null or p_days < 0 or p_days > 400 then raise exception 'Enter a valid number of days.'; end if;
  select * into r from public.leave_requests where id = p_leave;
  if not found or r.status <> 'approved' then raise exception 'Only approved leave has consumption records.'; end if;
  select days into old_days from public.leave_consumption where leave_request_id = p_leave and year = p_year;
  perform set_config('app.consumption_correction', 'on', true);
  insert into public.leave_consumption (leave_request_id, user_id, leave_type, year, days, basis, note)
  values (r.id, r.user_id, r.type, p_year, p_days, 'operator_correction', btrim(p_reason))
  on conflict (leave_request_id, year) do update set days = excluded.days, basis = 'operator_correction', note = excluded.note, status = 'active', released_at = null;
  perform set_config('app.consumption_correction', 'off', true);
  insert into public.audit_logs(actor_name, action, detail)
  values ('Database operator', 'Leave consumption corrected',
          format('%s — %s %s to %s, year %s: %s -> %s day(s) — %s',
                 (select full_name from public.profiles where id = r.user_id), r.type, r.start_date, r.end_date, p_year,
                 coalesce(old_days::text, 'none'), p_days, btrim(p_reason)));
end $$;
revoke all on function public.operator_correct_leave_consumption(uuid, int, numeric, text) from public, anon, authenticated;
grant execute on function public.operator_correct_leave_consumption(uuid, int, numeric, text) to service_role;

-- =====================================================================
-- 5. Balances: approved = snapshots, pending = live schedule-aware reservation
-- =====================================================================
create or replace function public._leave_approved_days(p_user uuid, p_type public.leave_type, p_year int, p_exclude uuid default null)
returns numeric language sql stable security definer set search_path = '' as $$
  select coalesce(sum(c.days), 0) from public.leave_consumption c
  where c.user_id = p_user and c.leave_type = p_type and c.year = p_year and c.status = 'active'
    and c.leave_request_id is distinct from p_exclude
$$;
revoke all on function public._leave_approved_days(uuid, public.leave_type, int, uuid) from public;

create or replace function public._leave_pending_days(p_user uuid, p_type public.leave_type, p_year int, p_exclude uuid default null)
returns numeric language sql stable security definer set search_path = '' as $$
  select coalesce(sum(public.employee_leave_days(l.user_id, l.start_date, l.end_date, l.half, p_year)), 0)
  from public.leave_requests l
  where l.user_id = p_user and l.type = p_type and l.status = 'pending' and l.id is distinct from p_exclude
    and extract(year from l.start_date)::int <= p_year and extract(year from l.end_date)::int >= p_year
$$;
revoke all on function public._leave_pending_days(uuid, public.leave_type, int, uuid) from public;

create or replace function public._leave_balance(p_user uuid, p_year integer)
returns table(type public.leave_type, allocated numeric, used numeric, pending numeric, remaining numeric)
language sql stable security definer set search_path = '' as $$
  select p.type, p.days_per_year, x.used, x.pending,
         case when p.days_per_year is null then null else p.days_per_year - x.used - x.pending end
  from public.leave_policies p
  cross join lateral (select public._leave_approved_days(p_user, p.type, p_year) as used,
                             public._leave_pending_days(p_user, p.type, p_year) as pending) x
  order by p.type
$$;

create or replace function public._assert_leave_balance(p_user uuid, p_type public.leave_type, p_start date, p_end date, p_half text, p_days numeric, p_exclude uuid)
returns void language plpgsql stable security definer set search_path = '' as $$
declare
  alloc numeric;
  yr    int;
  used  numeric;
  addl  numeric;
begin
  select days_per_year into alloc from public.leave_policies where type = p_type;
  if alloc is null then return; end if;   -- explicitly unlimited leave type
  for yr in select generate_series(extract(year from p_start)::int, extract(year from p_end)::int) loop
    used := public._leave_approved_days(p_user, p_type, yr, p_exclude) + public._leave_pending_days(p_user, p_type, yr, p_exclude);
    addl := public.employee_leave_days(p_user, p_start, p_end, p_half, yr);
    if used + addl > alloc then
      raise exception 'Not enough % leave in %: % day(s) left, % requested for that year.',
        p_type, yr, greatest(alloc - used, 0), addl;
    end if;
  end loop;
end $$;

-- =====================================================================
-- 6. Leave request trigger (rebuilt from 0010)
-- =====================================================================
create or replace function public.leave_before_write()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  needs_check boolean;
  submitting boolean;
  editing_pending boolean := false;
  content_changed boolean := false;
  today date := public.org_today();
begin
  new.updated_at := now();
  submitting := new.status = 'pending' and (tg_op = 'INSERT' or old.status is distinct from 'pending');

  if tg_op = 'UPDATE' then
    content_changed := (old.type, old.start_date, old.end_date, old.half, old.reason)
                       is distinct from (new.type, new.start_date, new.end_date, new.half, new.reason);
    if old.status = 'pending' and new.status = 'draft' then
      raise exception 'A submitted request cannot be turned back into a draft. Edit it within 30 minutes of submitting, or cancel it.';
    end if;
    editing_pending := old.status = 'pending' and new.status = 'pending' and not public._routing_internal() and content_changed;
    if auth.uid() is not null and not public._routing_internal()
       and old.status in ('approved', 'rejected', 'cancelled') and content_changed then
      raise exception 'This leave request has already been %, so the editing window is closed.', old.status;
    end if;
    if editing_pending and auth.uid() is not null then
      if old.user_id <> auth.uid() then
        raise exception 'Only the requester can edit this leave request.';
      end if;
      if old.decided_at is not null or old.edit_until is null or clock_timestamp() >= old.edit_until then
        raise exception 'The 30-minute editing window for this leave request has closed. You can cancel it instead.';
      end if;
    end if;
  end if;

  -- text rule (BUG-LV-06): never truncated; enforced for new and changed reasons
  if tg_op = 'INSERT' or new.reason is distinct from old.reason then
    perform public._check_text('The reason', new.reason, 1000);
  end if;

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
    if (submitting or editing_pending) and coalesce(btrim(new.reason), '') = '' then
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
    new.edit_until        := now() + interval '30 minutes';
    new.decided_by := null; new.decided_at := null; new.decision_note := null;
  elsif tg_op = 'UPDATE' then
    new.approval_route    := case when public._routing_internal() then new.approval_route else old.approval_route end;
    new.submitted_at      := old.submitted_at;
    new.last_submitted_at := old.last_submitted_at;
    new.edit_until        := old.edit_until;
    if editing_pending and auth.uid() is not null then
      perform public._require_approver(new.user_id, old.approval_route);
    end if;
  else
    new.approval_route := null; new.submitted_at := null; new.last_submitted_at := null; new.edit_until := null;
  end if;

  -- server-generated content version (APR-01): any content change or (re)submission
  if tg_op = 'INSERT' then
    new.revision := 1;
  elsif content_changed or submitting then
    new.revision := old.revision + 1;
  else
    new.revision := old.revision;
  end if;

  -- working days from the employee's EFFECTIVE schedule + holidays (BUG-LV-01/07);
  -- recalculated on every submission so an approver never sees a stale amount
  if tg_op = 'INSERT' or submitting
     or (old.start_date, old.end_date, old.half) is distinct from (new.start_date, new.end_date, new.half) then
    if new.half <> 'none' and new.start_date <> new.end_date then
      raise exception 'Half-day leave must be a single day.';
    end if;
    new.days := public.employee_leave_days(new.user_id, new.start_date, new.end_date, new.half);
    if new.days = 0 then
      if new.half <> 'none' and public.is_work_day(new.user_id, new.start_date) then
        raise exception 'The % session on % has no scheduled working time in your working schedule, so it cannot be taken as half-day leave.',
          case new.half when 'AM' then 'morning' else 'afternoon' end, new.start_date;
      end if;
      raise exception 'These dates contain no working days in your working schedule (non-working days and company holidays only).';
    end if;
  else
    new.days := old.days;
  end if;

  needs_check := new.status = 'pending'
    and (tg_op = 'INSERT' or old.status is distinct from 'pending'
         or old.start_date <> new.start_date or old.end_date <> new.end_date
         or old.type <> new.type or old.half <> new.half or old.days <> new.days);
  if needs_check then
    perform pg_advisory_xact_lock(hashtextextended(new.user_id::text || ':leave', 0));
    perform pg_advisory_xact_lock(hashtextextended(new.user_id::text || ':' || new.type::text, 0));
    if exists (select 1 from public.leave_requests l
               where l.user_id = new.user_id and l.id <> new.id
                 and l.status in ('pending', 'approved')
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

-- =====================================================================
-- 7. Leave decisions: mandatory revision + re-validation (APR-01/05/06)
-- =====================================================================
do $d$
declare r record;
begin
  for r in select p.oid::regprocedure as sig
           from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'decide_leave'
  loop
    raise notice 'UPDATE 0011: dropping old signature %', r.sig;
    execute 'drop function ' || r.sig;
  end loop;
end $d$;

create function public.decide_leave(p_id uuid, p_decision text, p_note text, p_revision integer)
returns void language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  owner uuid;
  r     public.leave_requests;
  route text;
  actor text;
  emp   text;
  label text;
  now_days numeric;
  note  text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_decision is null or p_decision not in ('approved', 'rejected', 'changes') then raise exception 'Invalid decision.'; end if;
  if p_revision is null then
    raise exception 'The reviewed version of this request is missing. Refresh the page, review the request and decide again.';
  end if;
  perform public._check_text('The decision comment', note, 500);
  select user_id into owner from public.leave_requests where id = p_id;
  if not found then raise exception 'Leave request not found.'; end if;
  perform 1 from public.profiles where id in (owner, me) order by id for share;
  select * into r from public.leave_requests where id = p_id for update;
  if r.user_id = me then raise exception 'You cannot decide your own leave request.'; end if;
  route := public._approval_route(r.user_id);
  if not public.can_decide_request(r.user_id, route) then
    raise exception '%', public._decide_refusal(r.user_id);
  end if;
  if r.status <> 'pending' then raise exception 'This request is no longer pending.'; end if;
  if r.revision <> p_revision then
    raise exception 'This leave request was edited by the requester after you opened it. Review the updated details and decide again.';
  end if;
  if p_decision <> 'approved' and note is null then
    raise exception 'Please add a note so the employee knows why.';
  end if;

  if p_decision = 'approved' then
    perform pg_advisory_xact_lock(hashtextextended(r.user_id::text || ':leave', 0));
    perform pg_advisory_xact_lock(hashtextextended(r.user_id::text || ':' || r.type::text, 0));
    -- the amount the approver reviewed must still be the amount consumed (APR-06)
    now_days := public.employee_leave_days(r.user_id, r.start_date, r.end_date, r.half);
    if now_days <> r.days then
      raise exception 'The working days for this request changed after it was submitted (it shows % day(s); with the current working schedule and holidays it is % day(s)). Use Request changes so the requester can review and resubmit it.',
        r.days, now_days;
    end if;
    if exists (select 1 from public.leave_requests l
               where l.user_id = r.user_id and l.id <> r.id and l.status in ('pending', 'approved')
                 and l.start_date <= r.end_date and l.end_date >= r.start_date
                 and not (l.half <> 'none' and r.half <> 'none' and l.start_date = r.start_date
                          and l.end_date = r.end_date and l.half <> r.half)) then
      raise exception 'This request now overlaps another pending or approved leave request. Use Request changes or Reject.';
    end if;
    perform public._assert_leave_balance(r.user_id, r.type, r.start_date, r.end_date, r.half, r.days, r.id);
    perform public._lock_worktime(r.user_id);
  end if;

  update public.leave_requests
     set status = p_decision::public.leave_status, decided_by = me, decided_at = now(), decision_note = note
   where id = p_id;

  label := case p_decision when 'approved' then 'Approved' when 'rejected' then 'Rejected' else 'Changes requested' end;
  perform public._log_leave(p_id, r.user_id, label, 'pending', p_decision, coalesce(note, ''));

  if p_decision = 'approved' then
    perform public.sync_leave_time_records(p_id, false);
  else
    perform public.revoke_leave_time_records(p_id);
  end if;

  select full_name into actor from public.profiles where id = me;
  select full_name into emp   from public.profiles where id = r.user_id;
  perform public._notify(r.user_id,
    case p_decision when 'approved' then 'leave_approved' when 'rejected' then 'leave_rejected' else 'changes' end,
    format('%s (%s) %s your %s leave (%s to %s).%s', actor, public._route_label(route),
           case p_decision when 'approved' then 'approved' when 'rejected' then 'rejected' else 'requested changes on' end,
           r.type, r.start_date, r.end_date,
           case when note is null then '' else ' "' || note || '"' end),
    case when p_decision = 'changes' then '/leave?edit=' || p_id else '/leave?tab=history' end);
  perform public._audit('Leave ' || lower(label), format('%s — %s %s to %s', emp, r.type, r.start_date, r.end_date));
end $$;
revoke all on function public.decide_leave(uuid, text, text, integer) from public, anon;
grant execute on function public.decide_leave(uuid, text, text, integer) to authenticated;

create or replace function public.decide_leave_cancellation(p_id uuid, p_decision text, p_note text default '')
returns void language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  owner uuid;
  cr    public.leave_cancellation_requests;
  r     public.leave_requests;
  route text;
  actor text;
  emp   text;
  note  text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_decision is null or p_decision not in ('approved', 'rejected') then raise exception 'Invalid decision.'; end if;
  perform public._check_text('The decision comment', note, 500);
  select requested_by into owner from public.leave_cancellation_requests where id = p_id;
  if not found then raise exception 'Cancellation request not found.'; end if;
  perform 1 from public.profiles where id in (owner, me) order by id for share;
  select * into cr from public.leave_cancellation_requests where id = p_id for update;
  if cr.status <> 'pending' then raise exception 'This cancellation request has already been decided.'; end if;
  if cr.requested_by = me then raise exception 'You cannot decide your own cancellation request.'; end if;

  select * into r from public.leave_requests where id = cr.leave_request_id for update;
  if not found then raise exception 'Leave request not found.'; end if;

  route := public._approval_route(cr.requested_by);
  if not public.can_decide_request(cr.requested_by, route) then
    raise exception '%', public._decide_refusal(cr.requested_by);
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
      format('%s (%s) approved cancelling your %s leave (%s to %s). Your balance has been restored.', actor,
             public._route_label(route), r.type, r.start_date, r.end_date), '/leave?tab=history');
    perform public._audit('Leave cancellation approved', format('%s — %s %s to %s', emp, r.type, r.start_date, r.end_date));
  else
    perform public._log_leave(r.id, r.user_id, 'Cancellation rejected', r.status::text, r.status::text, note);
    perform public._notify(cr.requested_by, 'info',
      format('%s (%s) declined to cancel your %s leave (%s to %s). It remains approved.%s', actor,
             public._route_label(route), r.type, r.start_date, r.end_date,
             case when note is null then '' else ' "' || note || '"' end), '/leave?tab=history');
    perform public._audit('Leave cancellation rejected', format('%s — %s %s to %s', emp, r.type, r.start_date, r.end_date));
  end if;
end $$;

create or replace function public.request_leave_cancellation(p_leave uuid, p_reason text)
returns uuid language plpgsql security definer set search_path = '' as $$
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
  if not public._has_personal_workflow(me) then
    raise exception 'The % role does not have personal leave, so there is nothing to cancel.', public._role_label(public.me_role());
  end if;
  select * into r from public.leave_requests where id = p_leave for update;
  if not found or r.user_id <> me then raise exception 'Leave request not found.'; end if;
  if r.status <> 'approved' then raise exception 'Only approved leave can have a cancellation request.'; end if;
  if r.start_date <= today then
    raise exception 'This leave has already started. Approved leave can only be cancelled in advance — please contact HR for past or in-progress leave.';
  end if;
  if reason is null then raise exception 'Please give a reason for cancelling this leave.'; end if;
  perform public._check_text('The cancellation reason', reason, 1000);
  if exists (select 1 from public.leave_cancellation_requests where leave_request_id = p_leave and status = 'pending') then
    raise exception 'A cancellation request for this leave is already waiting for a decision.';
  end if;

  route := public._approval_route(me);
  perform public._require_approver(me, route);
  insert into public.leave_cancellation_requests (leave_request_id, requested_by, request_reason, status, approval_route)
  values (p_leave, me, reason, 'pending', route) returning id into new_id;

  perform public._log_leave(p_leave, me, 'Cancellation requested', r.status::text, r.status::text, reason);
  select full_name into who from public.profiles where id = me;
  perform public._notify_route(me, route, 'approval',
    format('%s asked to cancel approved %s leave (%s to %s).', who, r.type, r.start_date, r.end_date), '/approvals?tab=cancellations');
  perform public._audit('Leave cancellation requested', format('%s — %s %s to %s (to %s)', who, r.type, r.start_date, r.end_date, public._route_label(route)));
  return new_id;
end $$;

-- =====================================================================
-- 8. Leave <-> time sync under the per-employee lock (BUG-TS-10)
-- =====================================================================
create or replace function public.sync_leave_time_records(p_leave uuid, p_historical boolean default false)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  r    public.leave_requests;
  s    public.work_schedule;
  d    date;
  sess text;
  mins int;
  n    int := 0;
begin
  select * into r from public.leave_requests where id = p_leave for update;
  if not found then raise exception 'Leave request not found.'; end if;
  perform public._lock_worktime(r.user_id);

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
      if mins > 0 then
        insert into public.leave_time_records
          (leave_request_id, user_id, work_date, leave_type, leave_session, leave_minutes, status, historical_estimate)
        values (p_leave, r.user_id, d, r.type, sess, mins, 'active', p_historical)
        on conflict (leave_request_id, work_date) do update
          set leave_type = excluded.leave_type, leave_session = excluded.leave_session,
              leave_minutes = excluded.leave_minutes, status = 'active', revoked_at = null,
              historical_estimate = excluded.historical_estimate, updated_at = now();
        n := n + 1;
      end if;
    end if;
    d := d + 1;
  end loop;

  perform public._detect_leave_conflicts(p_leave);
  return n;
end $$;

create or replace function public.revoke_leave_time_records(p_leave uuid)
returns integer language plpgsql security definer set search_path = '' as $$
declare n int; u uuid;
begin
  select user_id into u from public.leave_requests where id = p_leave;
  if u is not null then perform public._lock_worktime(u); end if;
  update public.leave_time_records
     set status = 'revoked', revoked_at = coalesce(revoked_at, now()), updated_at = now()
   where leave_request_id = p_leave and status = 'active';
  get diagnostics n = row_count;
  update public.time_leave_conflicts
     set status = 'resolved', resolution_type = 'leave_cancelled',
         resolution_note = coalesce(resolution_note, 'Leave cancelled — conflict cleared automatically.'),
         resolved_at = now(), updated_at = now()
   where leave_request_id = p_leave and status = 'open';
  return n;
end $$;

-- Does logged work on this day still overlap this approved leave? (BUG-TS-03/04)
create or replace function public._overlap_remains(p_user uuid, p_date date, p_leave uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from public.leave_time_records l
    join public.time_entries t on t.user_id = l.user_id and t.work_date = l.work_date
    where l.user_id = p_user and l.work_date = p_date and l.status = 'active'
      and (p_leave is null or l.leave_request_id = p_leave)
      and public._entry_hits_leave((extract(epoch from t.start_time) / 60)::int, (extract(epoch from t.end_time) / 60)::int,
                                   l.leave_session, public.get_employee_work_schedule(p_user, p_date)))
$$;
revoke all on function public._overlap_remains(uuid, date, uuid) from public;

-- Overlap that has NOT been explicitly accepted by the authorised approver.
create or replace function public._unresolved_overlap(p_user uuid, p_date date)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from public.leave_time_records l
    where l.user_id = p_user and l.work_date = p_date and l.status = 'active'
      and public._overlap_remains(p_user, p_date, l.leave_request_id)
      and not exists (select 1 from public.time_leave_conflicts c
                      where c.user_id = p_user and c.work_date = p_date and c.leave_request_id = l.leave_request_id
                        and c.status = 'resolved' and c.resolution_type = 'accepted'))
$$;
revoke all on function public._unresolved_overlap(uuid, date) from public;

create or replace function public.resolve_time_leave_conflict(p_id uuid, p_action text, p_note text default '')
returns void language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  owner uuid;
  c     public.time_leave_conflicts;
  note  text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_action is null or p_action not in ('accepted', 'timesheet_corrected', 'other') then raise exception 'Invalid resolution.'; end if;
  perform public._check_text('The resolution note', note, 500);
  select user_id into owner from public.time_leave_conflicts where id = p_id;
  if not found then raise exception 'Conflict not found.'; end if;
  perform 1 from public.profiles where id in (owner, me) order by id for share;
  perform public._lock_worktime(owner);
  select * into c from public.time_leave_conflicts where id = p_id for update;
  if c.status <> 'open' then raise exception 'This conflict has already been resolved.'; end if;
  if c.user_id = me then raise exception 'You cannot resolve a conflict on your own timesheet.'; end if;
  if not public.can_decide_request(c.user_id, public._approval_route(c.user_id)) then
    raise exception 'Only the employee''s assigned approver can resolve this conflict.';
  end if;
  if note is null then raise exception 'Please add a note explaining how the conflict was resolved.'; end if;
  -- "corrected" / "other" must be TRUE: the work may no longer overlap the leave (BUG-TS-04).
  -- Keeping the overlap is only possible as an explicit, audited exception ("accepted").
  if p_action <> 'accepted' and public._overlap_remains(c.user_id, c.work_date, c.leave_request_id) then
    raise exception 'The logged work on % still overlaps the approved leave, so it cannot be marked as corrected. Ask the employee to correct the timesheet (Request changes), or record an explicit exception with "Accept as-is".', c.work_date;
  end if;

  update public.time_leave_conflicts
     set status = 'resolved', resolution_type = p_action, resolution_note = note,
         resolved_by = me, resolved_at = now(), updated_at = now()
   where id = p_id;

  perform public._notify(c.user_id, 'info',
    format('A work/leave conflict on %s was resolved by your approver. "%s"', c.work_date, note), '/timesheet?tab=week');
  perform public._audit(case when p_action = 'accepted' then 'Conflict accepted as exception' else 'Conflict resolved' end,
    format('%s on %s (%s)', (select full_name from public.profiles where id = c.user_id), c.work_date, p_action));
end $$;

-- =====================================================================
-- 9. Timesheets: revisions, tracks_time, limits, real-clock deadlines
-- =====================================================================
create or replace function public.time_entry_bump_revision()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if public._ts_internal() then return null; end if;     -- workflow status changes only
  if tg_op = 'UPDATE'
     and (new.project_id, new.task, new.description, new.start_time, new.end_time, new.break_min, new.work_date, new.user_id)
         is not distinct from (old.project_id, old.task, old.description, old.start_time, old.end_time, old.break_min, old.work_date, old.user_id) then
    return null;
  end if;
  update public.daily_timesheets set revision = revision + 1, updated_at = now()
   where user_id = coalesce(new.user_id, old.user_id) and work_date = coalesce(new.work_date, old.work_date);
  return null;
end $$;
create trigger time_entries_zz_revision after insert or update or delete on public.time_entries
  for each row execute function public.time_entry_bump_revision();

create or replace function public.timesheet_date_open(p_user uuid, p_date date)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  today   date := public.org_today();
  n       int;
  used    int;
begin
  if not public._can_view_person(p_user) then raise exception 'Not allowed.'; end if;
  if p_date is null or p_date > today then return false; end if;
  if p_date = today then return true; end if;
  select timesheet_backdate_days into n from public.org_settings where id;
  if coalesce(n, 0) <= 0 then return false; end if;
  if not public.is_work_day(p_user, p_date) then return false; end if;
  select count(*) into used
  from generate_series(p_date, today - 1, interval '1 day') g
  where public.is_work_day(p_user, g::date);
  return used <= n;
end $$;

create or replace function public.timesheet_day_editable(p_user uuid, p_date date)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(
    p_user = auth.uid() and public.is_member() and public._has_personal_workflow(p_user)
    and exists (select 1 from public.profiles pr where pr.id = p_user and pr.tracks_time) and
    case
      when s.id is null           then public.timesheet_date_open(p_user, p_date)
      when s.status = 'draft'     then public.timesheet_date_open(p_user, p_date)
      when s.status = 'changes'   then true
      when s.status = 'submitted' then s.reviewed_at is null and clock_timestamp() < s.edit_until
      else false
    end, false)
  from (select 1) one
  left join public.daily_timesheets s on s.user_id = p_user and s.work_date = p_date
$$;

create or replace function public.time_entry_daily_rules()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  s      public.daily_timesheets;
  today  date := public.org_today();
  others int;
  sch    public.work_schedule;
  lr     record;
  uid    uuid;
begin
  if public._ts_internal() or auth.uid() is null then
    return coalesce(new, old);
  end if;
  uid := coalesce(new.user_id, old.user_id);
  -- serialise with leave approval / sync / timesheet decisions for this person (BUG-TS-10)
  perform public._lock_worktime(uid);
  -- time tracking must be switched on for every normal mutation (BUG-TS-05)
  if not exists (select 1 from public.profiles where id = uid and tracks_time) then
    raise exception 'Time tracking is not switched on for your account, so time entries cannot be added, changed or deleted. Your past entries are kept.';
  end if;

  if tg_op = 'DELETE' then
    select * into s from public.daily_timesheets
     where user_id = old.user_id and work_date = old.work_date for update;
    if found then
      -- clock_timestamp(): the real time AFTER any wait for the lock (BUG-TS-09)
      if s.status in ('approved', 'rejected')
         or (s.status = 'submitted' and (s.reviewed_at is not null or clock_timestamp() >= s.edit_until))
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
  if new.end_time <= new.start_time then
    raise exception 'The end time must be later than the start time.';
  end if;
  perform public._check_text('Task', new.task, 200, true);
  perform public._check_text('Work description', new.description, 1000, true);
  if new.break_min is null or new.break_min < 0 then raise exception 'Break must be 0 minutes or more.'; end if;
  if new.break_min > 600 then raise exception 'The break cannot be more than 600 minutes.'; end if;
  if new.break_min >= extract(epoch from (new.end_time - new.start_time)) / 60 then
    raise exception 'The break must be shorter than the time between start and end.';
  end if;

  if (tg_op = 'INSERT' or new.project_id is distinct from old.project_id)
     and not public._can_log_to_project(new.user_id, new.project_id) then
    raise exception 'You are not assigned to this project (or it is archived). Ask the project manager to add you to the project team.';
  end if;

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
    if clock_timestamp() >= s.edit_until then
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

create or replace function public.submit_timesheet_day(p_date date default null)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  d     date := coalesce(p_date, public.org_today());
  s     public.daily_timesheets;
  n     int;
  who   text;
  role_ public.app_role;
  route text;
  resub boolean;
  appr  uuid;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not public._has_personal_workflow(me) then
    raise exception 'The % role does not have a personal timesheet.', public._role_label(public.me_role());
  end if;
  if not exists (select 1 from public.profiles where id = me and tracks_time) then
    raise exception 'Time tracking is not switched on for your account.';
  end if;
  if d > public.org_today() then raise exception 'A future day cannot be submitted.'; end if;

  perform public._lock_worktime(me);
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
               and (coalesce(btrim(task), '') = '' or coalesce(btrim(description), '') = ''
                    or char_length(task) > 200 or char_length(description) > 1000 or break_min > 600)) then
    raise exception 'Every entry needs a task (up to 200 characters), a work description (up to 1,000 characters) and a break of at most 600 minutes before the timesheet can be submitted.';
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
         revision          = revision + 1,
         updated_at        = now()
   where id = s.id;
  update public.time_entries
     set status = 'submitted', submitted_at = coalesce(submitted_at, now()), review_note = null
   where user_id = me and work_date = d and status in ('draft', 'changes', 'rejected');
  perform set_config('app.ts_internal', 'off', true);

  perform public._log_timesheet(s.id, me, d, case when resub then 'Resubmitted' else 'Submitted' end, s.status::text, 'submitted');

  select full_name, role into who, role_ from public.profiles where id = me;
  appr := public._assigned_approver(me);
  perform public._notify_route(me, route, 'approval',
    format('%s (%s) %s a timesheet for %s.', who, public._role_label(role_),
           case when resub then 'resubmitted' else 'submitted' end, d),
    '/approvals?tab=timesheets');
  perform public._audit(case when resub then 'Timesheet resubmitted' else 'Timesheet submitted' end,
                        format('%s — %s (%s entries, to %s %s)', who, d, n, public._route_label(route),
                               coalesce((select full_name from public.profiles where id = appr), '—')));
  return n;
end $$;

do $d$
declare r record;
begin
  for r in select p.oid::regprocedure as sig
           from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'decide_timesheet_day'
  loop
    raise notice 'UPDATE 0011: dropping old signature %', r.sig;
    execute 'drop function ' || r.sig;
  end loop;
end $d$;

create function public.decide_timesheet_day(p_user uuid, p_date date, p_decision text, p_note text, p_revision integer)
returns void language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  s     public.daily_timesheets;
  route text;
  actor text;
  emp   text;
  label text;
  note  text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_decision is null or p_decision not in ('approved', 'rejected', 'changes') then raise exception 'Invalid decision.'; end if;
  if p_revision is null then
    raise exception 'The reviewed version of this timesheet is missing. Refresh the page, review the timesheet and decide again.';
  end if;
  perform public._check_text('The decision comment', note, 500);
  if p_user = me then raise exception 'You cannot review your own timesheet.'; end if;

  perform 1 from public.profiles where id in (p_user, me) order by id for share;
  perform public._lock_worktime(p_user);
  select * into s from public.daily_timesheets where user_id = p_user and work_date = p_date for update;
  if not found or s.status <> 'submitted' then
    raise exception 'Nothing is waiting for review for this day.';
  end if;
  route := public._approval_route(p_user);
  if not public.can_decide_request(p_user, route) then
    raise exception '%', public._decide_refusal(p_user);
  end if;
  if s.revision <> p_revision then
    raise exception 'This timesheet was changed by the employee after you opened it. Refresh the page and review the latest entries before deciding.';
  end if;
  if p_decision <> 'approved' and note is null then
    raise exception 'Please add a note so the employee knows what to fix.';
  end if;
  if p_decision = 'approved' and public._unresolved_overlap(p_user, p_date) then
    raise exception 'This timesheet has work that overlaps approved leave on %. Resolve the work/leave conflict first (Approvals → Conflicts), or use Request changes so the employee can correct the entries.', p_date;
  end if;

  perform set_config('app.ts_internal', 'on', true);
  update public.daily_timesheets
     set status = p_decision::public.entry_status, reviewed_by = me, reviewed_at = now(),
         review_note = note, updated_at = now()
   where id = s.id;
  update public.time_entries
     set status = p_decision::public.entry_status, review_note = note
   where user_id = p_user and work_date = p_date and status = 'submitted';
  perform set_config('app.ts_internal', 'off', true);

  label := case p_decision when 'approved' then 'Approved' when 'rejected' then 'Rejected' else 'Changes requested' end;
  perform public._log_timesheet(s.id, p_user, p_date, label, 'submitted', p_decision, coalesce(note, ''));

  select full_name into actor from public.profiles where id = me;
  select full_name into emp   from public.profiles where id = p_user;
  perform public._notify(p_user,
    case p_decision when 'approved' then 'ts_approved' else 'changes' end,
    format('%s (%s) %s your timesheet for %s.%s', actor, public._route_label(route),
           case p_decision when 'approved' then 'approved' when 'rejected' then 'rejected' else 'requested changes on' end,
           p_date, case when note is null then '' else ' "' || note || '"' end),
    case when p_decision = 'changes' then '/timesheet?correct=' || p_date else '/timesheet?tab=history' end);
  perform public._audit('Timesheet ' || lower(label), format('%s — %s', emp, p_date));
end $$;
revoke all on function public.decide_timesheet_day(uuid, date, text, text, integer) from public, anon;
grant execute on function public.decide_timesheet_day(uuid, date, text, text, integer) to authenticated;

-- =====================================================================
-- 10. Privacy of schedule / leave-minute helpers (EXTRA-003, SEC-06)
-- =====================================================================
create or replace function public.employee_working_minutes_between(p_user uuid, p_from date, p_to date)
returns integer language plpgsql stable security definer set search_path = '' as $$
declare
  d date;
  total int := 0;
begin
  if not public._can_view_person(p_user) then raise exception 'Not allowed.'; end if;
  if p_from is null or p_to is null or p_to < p_from then return 0; end if;
  if p_to - p_from > 400 then raise exception 'Date range is too long.'; end if;
  d := p_from;
  while d <= p_to loop
    total := total + public.employee_working_minutes(p_user, d);
    d := d + 1;
  end loop;
  return total;
end $$;
revoke all on function public.employee_working_minutes_between(uuid, date, date) from public, anon;
grant execute on function public.employee_working_minutes_between(uuid, date, date) to authenticated;
revoke all on function public.timesheet_date_open(uuid, date) from public, anon;
grant execute on function public.timesheet_date_open(uuid, date) to authenticated;
-- internal only: they answered for ANY colleague (leave minutes, schedules)
revoke all on function public.employee_working_minutes(uuid, date)   from public, anon, authenticated;
revoke all on function public.employee_leave_minutes(uuid, date)     from public, anon, authenticated;
revoke all on function public.employee_available_minutes(uuid, date) from public, anon, authenticated;
revoke all on function public.is_work_day(uuid, date)                from public, anon, authenticated;

-- Per-day figures for one person in one call (own / authorised viewers only).
create or replace function public.person_days(p_user uuid, p_from date, p_to date)
returns table(work_date date, working_minutes integer, leave_minutes integer, holiday text, non_working boolean, full_leave boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() or not public._can_view_person(p_user) then raise exception 'Not allowed.'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 62 then raise exception 'Choose a range of at most 62 days.'; end if;
  return query
  select g::date,
         public.employee_working_minutes(p_user, g::date),
         public.employee_leave_minutes(p_user, g::date),
         (select h.name from public.holidays h where h.holiday_date = g::date),
         not (extract(isodow from g)::smallint = any ((public.get_employee_work_schedule(p_user, g::date)).work_days)),
         public.employee_working_minutes(p_user, g::date) > 0
           and public.employee_leave_minutes(p_user, g::date) >= public.employee_working_minutes(p_user, g::date)
  from generate_series(p_from, p_to, interval '1 day') g
  order by 1;
end $$;
revoke all on function public.person_days(uuid, date, date) from public, anon;
grant execute on function public.person_days(uuid, date, date) to authenticated;

-- =====================================================================
-- 11. Team clash (BUG-LV-04/08), availability (BUG-DB-01/04/05), overview (BUG-DB-06)
-- =====================================================================
create or replace function public.team_leave_clash(p_start date, p_end date, p_half text default 'none')
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  me_mgr uuid;
  empty  jsonb := jsonb_build_object('affected', 0, 'approved', 0, 'pending', 0, 'approved_people', 0, 'pending_people', 0, 'members', '[]'::jsonb);
  res    jsonb;
begin
  if auth.uid() is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not public._has_personal_workflow(auth.uid()) then return empty; end if;
  if p_start is null or p_end is null or p_end < p_start then return empty; end if;
  if p_end - p_start > 400 then raise exception 'Date range is too long.'; end if;
  if coalesce(p_half, 'none') not in ('none', 'AM', 'PM') then raise exception 'Invalid session.'; end if;
  select manager_id into me_mgr from public.profiles where id = auth.uid();

  with team as (
    select p.id, p.full_name from public.profiles p
    where p.active and p.id <> auth.uid()
      and p.manager_id is not distinct from me_mgr and me_mgr is not null
  ),
  ov as (
    select t.id as uid, t.full_name, l.status, l.start_date, l.end_date, l.half
    from team t
    join public.leave_requests l on l.user_id = t.id
     and l.status in ('pending', 'approved')
     and l.start_date <= p_end and l.end_date >= p_start
     and not (coalesce(p_half, 'none') <> 'none' and l.half <> 'none'
              and l.start_date = p_start and l.end_date = p_end and p_start = p_end and l.half <> p_half)
  )
  select jsonb_build_object(
    'affected', count(distinct uid),                                     -- people, by id (BUG-LV-08)
    'approved', count(*) filter (where status = 'approved'),             -- requests
    'pending',  count(*) filter (where status = 'pending'),
    'approved_people', count(distinct uid) filter (where status = 'approved'),
    'pending_people',  count(distinct uid) filter (where status = 'pending'),
    'members',  coalesce(jsonb_agg(jsonb_build_object(
                   'name', full_name, 'status', status, 'start_date', start_date, 'end_date', end_date,
                   'half', case when half = 'none' then null else half end) order by start_date, full_name), '[]'::jsonb)
  ) into res from ov;
  return coalesce(res, empty);
end $$;

create or replace function public.team_availability(p_date date)
returns table(user_id uuid, working_minutes integer, leave_minutes integer, available_minutes integer, full_leave boolean, am_leave boolean, pm_leave boolean, holiday boolean, non_working boolean, pending_leave boolean, open_conflict boolean)
language plpgsql stable security definer set search_path = '' as $$
declare
  me       uuid := auth.uid();
  sees_all boolean := public.is_role('hr', 'chro', 'ceo');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  return query
  select x.id, x.wm, x.lm, greatest(0, x.wm - x.lm),
         -- full day: a full-day record, or AM + PM together cover the scheduled day (BUG-DB-04)
         x.has_full or (x.wm > 0 and x.lm >= x.wm) or (x.has_am and x.has_pm),
         x.has_am and not x.has_full, x.has_pm and not x.has_full,
         x.hol, x.nonwork, x.pend, x.conf
  from (
    select p.id, p.full_name,
           public.employee_working_minutes(p.id, p_date) as wm,
           public.employee_leave_minutes(p.id, p_date) as lm,
           exists (select 1 from public.leave_time_records r where r.user_id = p.id and r.work_date = p_date and r.status = 'active' and r.leave_session = 'full') as has_full,
           exists (select 1 from public.leave_time_records r where r.user_id = p.id and r.work_date = p_date and r.status = 'active' and r.leave_session = 'AM') as has_am,
           exists (select 1 from public.leave_time_records r where r.user_id = p.id and r.work_date = p_date and r.status = 'active' and r.leave_session = 'PM') as has_pm,
           exists (select 1 from public.holidays h where h.holiday_date = p_date) as hol,
           not (extract(isodow from p_date)::smallint = any ((public.get_employee_work_schedule(p.id, p_date)).work_days)) as nonwork,
           exists (select 1 from public.leave_requests l where l.user_id = p.id and l.status = 'pending' and l.start_date <= p_date and l.end_date >= p_date) as pend,
           exists (select 1 from public.time_leave_conflicts c where c.user_id = p.id and c.work_date = p_date and c.status = 'open') as conf
    from public.profiles p
    where p.active and (sees_all or p.id = me or public._assigned_approver(p.id) = me)
  ) x
  order by x.full_name;
end $$;

create or replace function public.org_overview(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  today date := public.org_today();
  res   jsonb;
begin
  if not public.is_role('hr', 'chro', 'ceo') then raise exception 'Not allowed.'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Invalid date range.'; end if;
  with people as (
    select p.id, p.role, coalesce(nullif(btrim(p.department), ''), 'Unassigned') as dept,
           public._has_personal_workflow(p.id) as workforce,
           public.employee_working_minutes(p.id, today) as wm,
           public.employee_leave_minutes(p.id, today) as lm
    from public.profiles p where p.active
  ),
  st as (
    select *, (workforce and wm > 0 and lm >= wm) as full_away,
              (workforce and lm > 0 and lm < wm) as part_away
    from people
  ),
  hours as (
    select t.project_id,
           sum(extract(epoch from (t.end_time - t.start_time)) / 3600 - t.break_min / 60.0) as h
    from public.time_entries t where t.status = 'approved' group by t.project_id
  )
  select jsonb_build_object(
    'active_employees', (select count(*) from st),                       -- all active accounts
    'workforce',        (select count(*) from st where workforce),       -- people with personal timesheet/leave
    'away_today',       (select count(*) from st where full_away),       -- fully absent (schedule-aware)
    'partial_today',    (select count(*) from st where part_away),       -- partially absent (half day)
    'scheduled_minutes_today', (select coalesce(sum(wm), 0) from st where workforce),
    'leave_minutes_today',     (select coalesce(sum(least(lm, wm)), 0) from st where workforce),
    'by_department', coalesce((
      select jsonb_agg(jsonb_build_object('department', d, 'headcount', n, 'away_today', a, 'partial_today', pa) order by n desc, d)
      from (select dept as d, count(*) as n, count(*) filter (where full_away) as a, count(*) filter (where part_away) as pa
            from st group by dept) x), '[]'::jsonb),
    'by_role', coalesce((
      select jsonb_object_agg(role, n) from (select role, count(*) as n from st group by role) r), '{}'::jsonb),
    'leave', (
      select jsonb_build_object(
        'pending',       count(*) filter (where status = 'pending'),
        'approved',      count(*) filter (where status = 'approved' and decided_at >= p_from and decided_at < p_to + 1),
        'rejected',      count(*) filter (where status = 'rejected' and decided_at >= p_from and decided_at < p_to + 1),
        'changes',       count(*) filter (where status = 'changes'  and decided_at >= p_from and decided_at < p_to + 1),
        'approved_days', coalesce(sum(days) filter (where status = 'approved' and start_date between p_from and p_to), 0))
      from public.leave_requests),
    'timesheets', (
      select jsonb_build_object(
        'pending',  count(*) filter (where status = 'submitted'),
        'approved', count(*) filter (where status = 'approved' and reviewed_at >= p_from and reviewed_at < p_to + 1),
        'rejected', count(*) filter (where status = 'rejected' and reviewed_at >= p_from and reviewed_at < p_to + 1),
        'changes',  count(*) filter (where status = 'changes'  and reviewed_at >= p_from and reviewed_at < p_to + 1))
      from public.daily_timesheets),
    'approved_hours', (
      select coalesce(round(sum(extract(epoch from (t.end_time - t.start_time)) / 3600 - t.break_min / 60.0)::numeric, 1), 0)
      from public.time_entries t where t.status = 'approved' and t.work_date between p_from and p_to),
    'projects', (
      select jsonb_build_object(
        'active',      count(*) filter (where p.status = 'active'),
        'archived',    count(*) filter (where p.status = 'archived'),
        'overdue',     count(*) filter (where p.status = 'active' and p.deadline < today),
        'over_budget', count(*) filter (where p.status = 'active' and p.planned_hours > 0
                                         and p.prior_hours + coalesce(h.h, 0) > p.planned_hours))
      from public.projects p left join hours h on h.project_id = p.id)
  ) into res;
  return res;
end $$;

-- Project effort only for legitimate viewers (PRJ-07, SEC-02): HR / CHRO / CEO
-- (existing aggregate reporting) and a project's own Project Manager.
create or replace function public.project_hours()
returns table(project_id uuid, approved_hours numeric, pending_hours numeric)
language sql stable security definer set search_path = '' as $$
  select t.project_id,
         coalesce(sum(extract(epoch from (t.end_time - t.start_time)) / 3600 - t.break_min / 60.0)
                  filter (where t.status = 'approved'), 0),
         coalesce(sum(extract(epoch from (t.end_time - t.start_time)) / 3600 - t.break_min / 60.0)
                  filter (where t.status = 'submitted'), 0)
  from public.time_entries t
  where public.is_member()
    and (public.is_role('hr', 'chro', 'ceo')
         or exists (select 1 from public.projects p where p.id = t.project_id and p.pm_id = auth.uid()))
  group by t.project_id
$$;

create or replace function public.leave_sync_report()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare res jsonb;
begin
  if not public.is_role('hr', 'chro', 'ceo') then raise exception 'Not allowed.'; end if;
  select jsonb_build_object(
    'approved_leave_requests', (select count(*) from public.leave_requests where status = 'approved'),
    'active_leave_records',    (select count(*) from public.leave_time_records where status = 'active'),
    'revoked_leave_records',   (select count(*) from public.leave_time_records where status = 'revoked'),
    'approved_leave_without_records', (
      select count(*) from public.leave_requests r
      where r.status = 'approved'
        and not exists (select 1 from public.leave_time_records l where l.leave_request_id = r.id and l.status = 'active')
        and public.employee_leave_days(r.user_id, r.start_date, r.end_date, r.half) > 0),
    'historical_estimates', (select count(*) from public.leave_time_records where status = 'active' and historical_estimate),
    'open_conflicts',       (select count(*) from public.time_leave_conflicts where status = 'open'),
    'pending_cancellations',(select count(*) from public.leave_cancellation_requests where status = 'pending'),
    'uncertain_consumption',(select count(*) from public.leave_consumption where status = 'active' and basis = 'legacy_split_uncertain')
  ) into res;
  return res;
end $$;

-- =====================================================================
-- 12. Leave request preview (BUG-LV-04/05, UX-05/06/07) — own requests only
-- =====================================================================
create or replace function public.leave_request_preview(p_type public.leave_type, p_start date, p_end date, p_half text default 'none', p_exclude uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  half  text := coalesce(p_half, 'none');
  alloc numeric;
  yrs   jsonb := '[]'::jsonb;
  yr    int;
  appr  numeric;
  pend  numeric;
  req   numeric;
  total numeric;
  excl  uuid;
  nonw  jsonb;
  hols  jsonb;
  mins  int;
begin
  if me is null or not public.is_member() or not public._has_personal_workflow(me) then raise exception 'Not allowed.'; end if;
  if p_start is null or p_end is null then return jsonb_build_object('error', 'Choose the first and last day.'); end if;
  if p_end < p_start then return jsonb_build_object('error', 'The last day cannot be earlier than the first day.'); end if;
  if p_end - p_start > 400 then return jsonb_build_object('error', 'Leave period is too long.'); end if;
  if half not in ('none', 'AM', 'PM') then return jsonb_build_object('error', 'Choose full day(s), morning or afternoon.'); end if;
  if half <> 'none' and p_start <> p_end then return jsonb_build_object('error', 'Half-day leave must be a single day.'); end if;
  -- only the caller's own request may be excluded (editing)
  select id into excl from public.leave_requests where id = p_exclude and user_id = me;

  total := public.employee_leave_days(me, p_start, p_end, half);
  mins  := public._leave_minutes_for(me, p_start, p_end, half);
  select coalesce(jsonb_agg(g::date order by g), '[]'::jsonb) into nonw
    from generate_series(p_start, p_end, interval '1 day') g
   where not (extract(isodow from g)::smallint = any ((public.get_employee_work_schedule(me, g::date)).work_days));
  select coalesce(jsonb_agg(jsonb_build_object('date', h.holiday_date, 'name', h.name) order by h.holiday_date), '[]'::jsonb) into hols
    from public.holidays h where h.holiday_date between p_start and p_end;

  select days_per_year into alloc from public.leave_policies where type = p_type;
  for yr in select generate_series(extract(year from p_start)::int, extract(year from p_end)::int) loop
    appr := public._leave_approved_days(me, p_type, yr, excl);
    pend := public._leave_pending_days(me, p_type, yr, excl);
    req  := public.employee_leave_days(me, p_start, p_end, half, yr);
    yrs := yrs || jsonb_build_object(
      'year', yr, 'unlimited', alloc is null, 'allocated', alloc, 'approved', appr, 'pending', pend,
      'requested', req, 'remaining_after', case when alloc is null then null else alloc - appr - pend - req end);
  end loop;

  return jsonb_build_object(
    'error', null,
    'days', total,
    'minutes', mins,
    'zero_session', half <> 'none' and total = 0 and public.is_work_day(me, p_start),
    'non_working', nonw,
    'holidays', hols,
    'years', yrs);
end $$;
revoke all on function public.leave_request_preview(public.leave_type, date, date, text, uuid) from public, anon;
grant execute on function public.leave_request_preview(public.leave_type, date, date, text, uuid) to authenticated;

-- =====================================================================
-- 13. Settings, schedules, holidays, policies (BUG-FM-01/03, BUG-ST-*)
-- =====================================================================
create or replace function public.org_settings_before_write()
returns trigger language plpgsql security definer set search_path = '' as $$
declare tz_ok boolean := true;
begin
  perform public._check_text('The organisation name', new.org_name, 120, true);
  begin
    perform now() at time zone new.timezone;
  exception when others then
    tz_ok := false;
  end;
  if new.timezone is null or btrim(new.timezone) = '' or not tz_ok then
    raise exception 'That time zone is not valid. Use a name such as Asia/Colombo or Europe/London.';
  end if;
  if new.allowed_email_domain is not null and new.allowed_email_domain !~ '^[a-z0-9.-]+\.[a-z]{2,}$' then
    raise exception 'Enter an email domain such as mycompany.com, or leave it empty.';
  end if;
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
  if new.timesheet_backdate_days is null or new.timesheet_backdate_days < 0 or new.timesheet_backdate_days > 30 then
    raise exception 'Backdating must be between 0 and 30 working days.';
  end if;
  return new;
end $$;

create or replace function public.set_employee_schedule(p_user uuid, p_effective_from date, p_work_days smallint[], p_day_start integer, p_break_start integer, p_break_end integer, p_day_end integer, p_note text default '')
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  me     uuid := auth.uid();
  new_id uuid;
  who    text;
  target public.profiles;
  hist   boolean;
begin
  if me is null or not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can change working schedules.';
  end if;
  select * into target from public.profiles where id = p_user;
  if not found or not target.active then
    raise exception 'Employee not found or inactive.';
  end if;
  -- the CEO and the System Administrator have no personal workflow (BUG-ST-05)
  if public._is_exempt_role(target.role) then
    raise exception 'The % has no personal timesheet or leave, so a personal working schedule cannot be assigned.', public._role_label(target.role);
  end if;
  if p_effective_from is null then raise exception 'Choose an effective date.'; end if;
  perform public._check_text('The note', p_note, 300);
  hist := p_effective_from < public.org_today();
  insert into public.employee_work_schedules
    (user_id, effective_from, work_days, day_start_min, break_start_min, break_end_min, day_end_min, note, created_by)
  values (p_user, p_effective_from, p_work_days, p_day_start, p_break_start, p_break_end, p_day_end, coalesce(btrim(p_note), ''), me)
  on conflict (user_id, effective_from) do update
    set work_days = excluded.work_days, day_start_min = excluded.day_start_min,
        break_start_min = excluded.break_start_min, break_end_min = excluded.break_end_min,
        day_end_min = excluded.day_end_min, note = excluded.note, created_by = me, updated_at = now()
  returning id into new_id;

  who := target.full_name;
  perform public._audit(case when hist then 'Employee schedule set (historical correction)' else 'Employee schedule set' end,
    format('%s — from %s%s', who, p_effective_from,
           case when hist then ' (effective date in the past; approved leave keeps its recorded consumption)' else '' end));
  if p_user <> me then
    perform public._notify(p_user, 'info', format('Your working schedule was updated, effective %s.', p_effective_from), '/timesheet');
  end if;
  return new_id;
end $$;

-- An override that has already taken effect is history: replace it from a new
-- date instead of deleting it (BUG-ST-02).
create or replace function public.clear_employee_schedule(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  me  uuid := auth.uid();
  rec public.employee_work_schedules;
  who text;
begin
  if me is null or not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can change working schedules.';
  end if;
  select * into rec from public.employee_work_schedules where id = p_id for update;
  if not found then raise exception 'Schedule override not found.'; end if;
  if rec.effective_from < public.org_today() then
    raise exception 'This schedule has been in effect since % and is part of the history used for past timesheets and leave. It cannot be removed. To change it, add a new schedule from today or a later date.', rec.effective_from;
  end if;
  delete from public.employee_work_schedules where id = p_id;
  select full_name into who from public.profiles where id = rec.user_id;
  perform public._audit('Employee schedule removed', format('%s — from %s (not yet in effect)', who, rec.effective_from));
end $$;

create or replace function public.holidays_before_write()
returns trigger language plpgsql set search_path = '' as $$
begin
  perform public._check_text('The holiday name', new.name, 120, true);
  if new.holiday_date is null then raise exception 'Choose a date.'; end if;
  return new;
end $$;
create trigger holidays_validate before insert or update on public.holidays
  for each row execute function public.holidays_before_write();

create or replace function public.save_leave_policies(p_policies jsonb)
returns void language plpgsql set search_path = '' as $$
declare
  policy_count int := cardinality(enum_range(null::public.leave_type));
  updated_count int;
begin
  if not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can save leave policies.';
  end if;
  if jsonb_typeof(p_policies) is distinct from 'array' then
    raise exception 'Send the full set of leave policies.';
  end if;
  -- the allowance must be given explicitly: a number, or JSON null for "unlimited" (BUG-FM-01)
  if exists (select 1 from jsonb_array_elements(p_policies) e
             where jsonb_typeof(e) <> 'object' or not (e ? 'days_per_year')
                or jsonb_typeof(e -> 'days_per_year') not in ('number', 'null')) then
    raise exception 'Every leave type needs an allowance in days, or must be marked as unlimited.';
  end if;
  if jsonb_array_length(p_policies) <> policy_count or exists (
    select 1
    from jsonb_to_recordset(p_policies) as p(type public.leave_type, days_per_year numeric, note text)
    where p.type is null or p.days_per_year not between 0 and 365 or p.note is null or length(p.note) > 300
       or (p.days_per_year is not null and p.days_per_year * 2 <> trunc(p.days_per_year * 2))
  ) then
    raise exception 'Enter a valid allowance (0–365 days, in whole or half days) and a note of up to 300 characters for every leave type.';
  end if;
  if (select count(distinct p.type) from jsonb_to_recordset(p_policies) as p(type public.leave_type)) <> policy_count then
    raise exception 'Send one policy for each leave type.';
  end if;

  update public.leave_policies as current_policy
     set days_per_year = p.days_per_year, note = p.note
    from jsonb_to_recordset(p_policies) as p(type public.leave_type, days_per_year numeric, note text)
   where current_policy.type = p.type;
  get diagnostics updated_count = row_count;
  if updated_count <> policy_count then
    raise exception 'Send one policy for each leave type.';
  end if;
end $$;

-- People whose approved + pending leave already exceeds a proposed allowance (BUG-ST-07).
create or replace function public.leave_policy_impact(p_policies jsonb)
returns table(type public.leave_type, year int, proposed numeric, employees_over int, max_committed numeric)
language plpgsql stable security definer set search_path = '' as $$
declare y0 int := extract(year from public.org_today())::int;
begin
  if not public.is_role('hr', 'chro') then raise exception 'Not allowed.'; end if;
  return query
  with prop as (
    select p.type, p.days_per_year from jsonb_to_recordset(p_policies) as p(type public.leave_type, days_per_year numeric)
    where p.days_per_year is not null
  ),
  used as (
    select pr.type, g.yr, u.id as uid,
           public._leave_approved_days(u.id, pr.type, g.yr) + public._leave_pending_days(u.id, pr.type, g.yr) as committed,
           pr.days_per_year
    from prop pr
    cross join generate_series(y0, y0 + 1) as g(yr)
    cross join public.profiles u
    where u.active and public._has_personal_workflow(u.id)
  )
  select u.type, u.yr, max(u.days_per_year), count(*) filter (where u.committed > u.days_per_year)::int, max(u.committed)
  from used u group by u.type, u.yr
  having count(*) filter (where u.committed > u.days_per_year) > 0
  order by 1, 2;
end $$;
revoke all on function public.leave_policy_impact(jsonb) from public, anon;
grant execute on function public.leave_policy_impact(jsonb) to authenticated;

-- Records a holiday change would touch (BUG-ST-06).
create or replace function public.holiday_change_impact(p_dates date[])
returns table(holiday_date date, approved_leave int, pending_leave int, approved_timesheets int, logged_entries int)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_role('hr', 'chro') then raise exception 'Not allowed.'; end if;
  if p_dates is null or cardinality(p_dates) > 400 then raise exception 'Too many dates.'; end if;
  return query
  select d,
         (select count(*)::int from public.leave_requests l where l.status = 'approved' and d between l.start_date and l.end_date),
         (select count(*)::int from public.leave_requests l where l.status = 'pending'  and d between l.start_date and l.end_date),
         (select count(*)::int from public.daily_timesheets s where s.status = 'approved' and s.work_date = d),
         (select count(*)::int from public.time_entries t where t.work_date = d)
  from unnest(p_dates) as d
  order by 1;
end $$;
revoke all on function public.holiday_change_impact(date[]) from public, anon;
grant execute on function public.holiday_change_impact(date[]) to authenticated;

-- Records a schedule change from a date would touch (BUG-ST-01/04).
create or replace function public.schedule_change_impact(p_user uuid, p_from date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_role('hr', 'chro') then raise exception 'Not allowed.'; end if;
  return jsonb_build_object(
    'historical', p_from < public.org_today(),
    'approved_leave', (select count(*) from public.leave_requests l where l.user_id = p_user and l.status = 'approved' and l.end_date >= p_from),
    'future_approved_leave', (select count(*) from public.leave_requests l where l.user_id = p_user and l.status = 'approved' and l.end_date >= greatest(p_from, public.org_today())),
    'pending_leave', (select count(*) from public.leave_requests l where l.user_id = p_user and l.status = 'pending' and l.end_date >= p_from),
    'timesheets', (select count(*) from public.daily_timesheets s where s.user_id = p_user and s.status <> 'draft' and s.work_date >= p_from));
end $$;
revoke all on function public.schedule_change_impact(uuid, date) from public, anon;
grant execute on function public.schedule_change_impact(uuid, date) to authenticated;

-- Approved / pending leave whose recorded days differ from today's schedule-aware
-- calculation (after holiday or schedule changes). Reconciliation only (BUG-ST-04, POL-08).
create or replace function public.leave_schedule_drift()
returns table(leave_request_id uuid, user_id uuid, full_name text, type public.leave_type, start_date date, end_date date, status public.leave_status, recorded_days numeric, current_days numeric)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_role('hr', 'chro') then raise exception 'Not allowed.'; end if;
  return query
  select l.id, l.user_id, p.full_name, l.type, l.start_date, l.end_date, l.status, l.days, x.cur
  from public.leave_requests l
  join public.profiles p on p.id = l.user_id
  cross join lateral (select public.employee_leave_days(l.user_id, l.start_date, l.end_date, l.half) as cur) x
  where l.status in ('approved', 'pending') and l.end_date >= public.org_today() and x.cur <> l.days
  order by l.start_date;
end $$;
revoke all on function public.leave_schedule_drift() from public, anon;
grant execute on function public.leave_schedule_drift() to authenticated;

-- =====================================================================
-- 14. Accounts (ADM-01/02/03/06/07, BUG-DB-09)
-- =====================================================================
create or replace function public.admin_email_in_use(p_email text)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare e text := lower(btrim(coalesce(p_email, '')));
begin
  if not public.is_active_admin() then raise exception 'Not allowed.'; end if;
  return exists (select 1 from public.profiles where lower(btrim(email)) = e)
      or exists (select 1 from auth.users where lower(btrim(email)) = e);
end $$;
revoke all on function public.admin_email_in_use(text) from public, anon;
grant execute on function public.admin_email_in_use(text) to authenticated;

create or replace function public.admin_account_impacts()
returns table(profile_id uuid, direct_reports int, report_pending_requests int, report_pending_cancellations int,
              report_open_conflicts int, owned_active_projects int, own_open_requests int)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_active_admin() then raise exception 'Not allowed.'; end if;
  return query
  select p.id,
         (select count(*)::int from public.profiles r where r.manager_id = p.id and r.active),
         (select count(*)::int from public.leave_requests l join public.profiles r on r.id = l.user_id where r.manager_id = p.id and l.status = 'pending')
           + (select count(*)::int from public.daily_timesheets s join public.profiles r on r.id = s.user_id where r.manager_id = p.id and s.status = 'submitted'),
         (select count(*)::int from public.leave_cancellation_requests c join public.profiles r on r.id = c.requested_by where r.manager_id = p.id and c.status = 'pending'),
         (select count(*)::int from public.time_leave_conflicts c join public.profiles r on r.id = c.user_id where r.manager_id = p.id and c.status = 'open'),
         (select count(*)::int from public.projects pr where pr.pm_id = p.id and pr.status = 'active'),
         (select count(*)::int from public.leave_requests l where l.user_id = p.id and l.status in ('draft', 'pending', 'changes'))
           + (select count(*)::int from public.daily_timesheets s where s.user_id = p.id and s.status in ('draft', 'submitted', 'changes'))
  from public.profiles p;
end $$;
revoke all on function public.admin_account_impacts() from public, anon;
grant execute on function public.admin_account_impacts() to authenticated;

-- The caller's own assigned approver, whatever that person's role (BUG-DB-09).
create or replace function public.my_approver()
returns table(approver_id uuid, full_name text, role public.app_role, active boolean, required_role public.app_role, valid boolean)
language sql stable security definer set search_path = '' as $$
  select a.id, a.full_name, a.role, a.active, public._required_approver_role(e.role),
         public._assigned_approver(e.id) is not null
  from public.profiles e
  left join public.profiles a on a.id = e.manager_id
  where e.id = auth.uid() and public.is_member()
$$;
revoke all on function public.my_approver() from public, anon;
grant execute on function public.my_approver() to authenticated;

-- =====================================================================
-- 15. Text / range rules for direct table writes (SEC-05, PRJ-03/04, FM-06)
-- =====================================================================
create or replace function public.projects_before_write()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' or new.name is distinct from old.name then
    perform public._check_text('The project name', new.name, 120, true);
  end if;
  if tg_op = 'INSERT' or new.description is distinct from old.description then
    perform public._check_text('The project description', new.description, 1000);
  end if;
  if (tg_op = 'INSERT' or (new.start_date, new.deadline) is distinct from (old.start_date, old.deadline))
     and new.start_date is not null and new.deadline is not null and new.deadline < new.start_date then
    raise exception 'The deadline cannot be before the start date.';
  end if;
  return new;
end $$;
create trigger projects_validate before insert or update on public.projects
  for each row execute function public.projects_before_write();

create or replace function public.profiles_text_rules()
returns trigger language plpgsql set search_path = '' as $$
begin
  -- Sign-up / Auth-created rows are not blocked here (the Auth trigger supplies the name);
  -- every application change of a field is checked.
  if tg_op = 'INSERT' then return new; end if;
  if new.full_name is distinct from old.full_name then perform public._check_text('The full name', new.full_name, 120, true); end if;
  if new.emp_no is distinct from old.emp_no then
    if new.emp_no is not null and btrim(new.emp_no) = '' then raise exception 'Leave the employee number empty instead of blank spaces.'; end if;
    perform public._check_text('The employee number', new.emp_no, 40);
  end if;
  if new.department is distinct from old.department then perform public._check_text('The department', new.department, 120); end if;
  if new.team is distinct from old.team then perform public._check_text('The team', new.team, 120); end if;
  if new.position is distinct from old.position then perform public._check_text('The position', new.position, 120); end if;
  return new;
end $$;
create trigger profiles_text before update on public.profiles
  for each row execute function public.profiles_text_rules();

create or replace function public.leave_policies_before_write()
returns trigger language plpgsql set search_path = '' as $$
begin
  perform public._check_text('The policy note', new.note, 300);
  return new;
end $$;
create trigger leave_policies_validate before insert or update on public.leave_policies
  for each row execute function public.leave_policies_before_write();

-- Staged CHECK constraints: added and validated only when no existing row
-- violates them; otherwise skipped (the triggers above still guard new writes)
-- and the rows are listed by public.qa_0011_preflight().
create function pg_temp.add_check(p_table text, p_name text, p_expr text)
returns void language plpgsql as $$
begin
  execute format('alter table public.%I add constraint %I check (%s) not valid', p_table, p_name, p_expr);
  begin
    execute format('alter table public.%I validate constraint %I', p_table, p_name);
  exception when check_violation then
    execute format('alter table public.%I drop constraint %I', p_table, p_name);
    raise notice 'UPDATE 0011: constraint %.% not added — existing rows need review (see public.qa_0011_preflight()).', p_table, p_name;
  end;
end $$;

do $checks$
begin
  perform pg_temp.add_check('time_entries', 'time_entries_task_len_chk', 'char_length(task) <= 200');
  perform pg_temp.add_check('time_entries', 'time_entries_description_len_chk', 'char_length(description) <= 1000');
  perform pg_temp.add_check('time_entries', 'time_entries_break_max_chk', 'break_min <= 600');
  perform pg_temp.add_check('leave_requests', 'leave_requests_reason_len_chk', 'char_length(reason) <= 1000');
  perform pg_temp.add_check('leave_requests', 'leave_requests_note_len_chk', 'decision_note is null or char_length(decision_note) <= 500');
  perform pg_temp.add_check('leave_cancellation_requests', 'lcr_reason_len_chk', 'char_length(request_reason) <= 1000');
  perform pg_temp.add_check('leave_cancellation_requests', 'lcr_note_len_chk', 'decision_note is null or char_length(decision_note) <= 500');
  perform pg_temp.add_check('daily_timesheets', 'daily_timesheets_note_len_chk', 'review_note is null or char_length(review_note) <= 500');
  perform pg_temp.add_check('time_leave_conflicts', 'tlc_note_len_chk', 'resolution_note is null or char_length(resolution_note) <= 500');
  perform pg_temp.add_check('projects', 'projects_name_chk', 'btrim(name) <> '''' and char_length(name) <= 120');
  perform pg_temp.add_check('projects', 'projects_description_len_chk', 'char_length(description) <= 1000');
  perform pg_temp.add_check('projects', 'projects_dates_chk', 'start_date is null or deadline is null or deadline >= start_date');
  perform pg_temp.add_check('org_settings', 'org_settings_name_chk', 'btrim(org_name) <> '''' and char_length(org_name) <= 120');
  perform pg_temp.add_check('holidays', 'holidays_name_chk', 'btrim(name) <> '''' and char_length(name) <= 120');
  perform pg_temp.add_check('leave_policies', 'leave_policies_note_len_chk', 'char_length(note) <= 300');
  perform pg_temp.add_check('employee_work_schedules', 'ews_note_len_chk', 'char_length(note) <= 300');
end $checks$;

-- Exact, case-insensitive email uniqueness for profiles (ADM-03), when the data allows it.
do $email$
begin
  if exists (select 1 from public.profiles group by lower(btrim(email)) having count(*) > 1) then
    raise notice 'UPDATE 0011: duplicate profile emails exist — unique email index not created (see public.qa_0011_preflight()).';
  else
    create unique index profiles_email_lower_key on public.profiles (lower(btrim(email)));
  end if;
end $email$;

-- =====================================================================
-- 16. Operator preflight / reconciliation report (read-only)
-- =====================================================================
create or replace function public.qa_0011_preflight()
returns table(category text, record_kind text, record_id text, detail text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is not null then raise exception 'This report is for a trusted database operator only.'; end if;
  return query
  select 'overlong_text', 'time_entry', t.id::text, format('%s %s: task %s / description %s characters', t.work_date, t.user_id, char_length(t.task), char_length(t.description))
    from public.time_entries t where char_length(t.task) > 200 or char_length(t.description) > 1000
  union all
  select 'blank_required_text', 'time_entry', t.id::text, format('%s: task or description is blank (status %s)', t.work_date, t.status)
    from public.time_entries t where btrim(t.task) = '' or btrim(t.description) = ''
  union all
  select 'break_over_limit', 'time_entry', t.id::text, format('%s: break %s minutes', t.work_date, t.break_min)
    from public.time_entries t where t.break_min > 600
  union all
  select 'overlong_text', 'leave_request', l.id::text, format('reason %s characters, decision note %s characters', char_length(l.reason), coalesce(char_length(l.decision_note), 0))
    from public.leave_requests l where char_length(l.reason) > 1000 or char_length(coalesce(l.decision_note, '')) > 500
  union all
  select 'overlong_text', 'leave_cancellation', c.id::text, 'reason or decision note too long'
    from public.leave_cancellation_requests c where char_length(c.request_reason) > 1000 or char_length(coalesce(c.decision_note, '')) > 500
  union all
  select 'overlong_text', 'timesheet', s.id::text, 'review note longer than 500 characters'
    from public.daily_timesheets s where char_length(coalesce(s.review_note, '')) > 500
  union all
  select 'overlong_text', 'conflict', c.id::text, 'resolution note longer than 500 characters'
    from public.time_leave_conflicts c where char_length(coalesce(c.resolution_note, '')) > 500
  union all
  select 'invalid_project', 'project', p.id::text, format('%s: name %s chars, deadline %s before start %s', p.code, char_length(p.name), p.deadline, p.start_date)
    from public.projects p where btrim(p.name) = '' or char_length(p.name) > 120 or char_length(p.description) > 1000
                               or (p.start_date is not null and p.deadline is not null and p.deadline < p.start_date)
  union all
  select 'profile_text', 'profile', p.id::text, format('%s: name/details empty or too long', p.email)
    from public.profiles p where btrim(p.full_name) = '' or char_length(p.full_name) > 120 or char_length(coalesce(p.emp_no, '')) > 40
                               or char_length(coalesce(p.department, '')) > 120 or char_length(coalesce(p.team, '')) > 120 or char_length(coalesce(p.position, '')) > 120
  union all
  select 'duplicate_email', 'profile', string_agg(p.id::text, ','), lower(btrim(p.email))
    from public.profiles p group by lower(btrim(p.email)) having count(*) > 1
  union all
  select 'leave_consumption_uncertain', 'leave_request', c.leave_request_id::text, c.note
    from public.leave_consumption c where c.basis = 'legacy_split_uncertain' and c.status = 'active'
  union all
  select 'leave_days_drift', 'leave_request', l.id::text,
         format('%s %s to %s (%s): recorded %s day(s), current schedule-aware calculation %s', l.type, l.start_date, l.end_date, l.status, l.days,
                public.employee_leave_days(l.user_id, l.start_date, l.end_date, l.half))
    from public.leave_requests l
   where l.status in ('approved', 'pending') and l.days <> public.employee_leave_days(l.user_id, l.start_date, l.end_date, l.half)
  union all
  select 'leave_records_inconsistent', 'leave_request', l.id::text, format('status %s with %s active absence record(s)', l.status, count(t.id))
    from public.leave_requests l join public.leave_time_records t on t.leave_request_id = l.id and t.status = 'active'
   where l.status <> 'approved' group by l.id, l.status
  union all
  select 'zero_minute_leave_record', 'leave_time_record', t.id::text, format('%s %s session has 0 minutes', t.work_date, t.leave_session)
    from public.leave_time_records t where t.status = 'active' and t.leave_minutes = 0
  union all
  select 'unresolved_conflict', 'conflict', c.id::text, format('%s: work still overlaps approved leave', c.work_date)
    from public.time_leave_conflicts c where c.status = 'open'
  union all
  select 'conflict_marked_corrected_but_overlaps', 'conflict', c.id::text, format('%s resolved as %s but the work still overlaps the leave', c.work_date, c.resolution_type)
    from public.time_leave_conflicts c
   where c.status = 'resolved' and c.resolution_type in ('timesheet_corrected', 'other')
     and public._overlap_remains(c.user_id, c.work_date, c.leave_request_id)
  union all
  select i.issue, 'profile', i.profile_id::text, i.detail from public.approval_routing_issues() i
  union all
  select 'exempt_role_schedule', 'employee_schedule', e.id::text, format('%s has a personal schedule override from %s', p.full_name, e.effective_from)
    from public.employee_work_schedules e join public.profiles p on p.id = e.user_id where public._is_exempt_role(p.role)
  union all
  select 'tracking_disabled_with_open_timesheet', 'timesheet', s.id::text, format('%s: %s while time tracking is off', s.work_date, s.status)
    from public.daily_timesheets s join public.profiles p on p.id = s.user_id
   where not p.tracks_time and s.status in ('draft', 'submitted', 'changes');
end $$;
revoke all on function public.qa_0011_preflight() from public, anon, authenticated;
grant execute on function public.qa_0011_preflight() to service_role;

-- =====================================================================
-- 17. Summary
-- =====================================================================
do $sum$
declare r record;
begin
  for r in select category, count(*) as n from public.qa_0011_preflight() group by category order by category loop
    raise notice 'UPDATE 0011 review item: % — % record(s)', r.category, r.n;
  end loop;
  raise notice 'UPDATE 0011 applied. Approved leave snapshots: %, flagged uncertain: %.',
    (select count(*) from public.leave_consumption),
    (select count(*) from public.leave_consumption where basis = 'legacy_split_uncertain');
end $sum$;

commit;
