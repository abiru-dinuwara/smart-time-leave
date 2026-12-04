begin;

-- Serialize work and leave changes for one employee. Row-level table writes
-- can already hold tuple locks, so they fail promptly when a workflow holds
-- the employee lock. RPCs take the lock before locking workflow rows.
create function public._employee_work_lock(p_user uuid, p_try boolean default false)
returns void language plpgsql security definer set search_path = '' as $$
declare k bigint := hashtextextended(p_user::text || ':work-leave', 0);
begin
  if p_try then
    if not pg_try_advisory_xact_lock(k) then
      raise exception 'Another change is in progress for this employee. Refresh and retry.' using errcode = '55P03';
    end if;
  else
    perform pg_advisory_xact_lock(k);
  end if;
end $$;

alter table public.daily_timesheets add column review_revision uuid not null default gen_random_uuid();
alter table public.leave_requests add column review_revision uuid not null default gen_random_uuid();
alter table public.leave_requests add column submitted_schedule_digest text;
alter table public.leave_time_records add column approved_schedule public.work_schedule;

-- An approved record's persisted absence dates and minutes are the snapshot.
-- Pre-0011 records have no schedule snapshot and retain their original values.
create function public._scheduled_leave(p_user uuid, p_start date, p_end date, p_half text)
returns table (work_date date, days numeric, minutes int, schedule public.work_schedule)
language sql stable security definer set search_path = '' as $$
  select p_start + d, case when p_half = 'none' then 1.0 else 0.5 end, x.minutes, s
  from generate_series(0, case when isfinite(p_start) and isfinite(p_end) then p_end - p_start end) d
  cross join lateral public.get_employee_work_schedule(p_user, p_start + d) s
  cross join lateral (select public.employee_session_minutes(s, p_half) as minutes) x
  where public.is_work_day(p_user, p_start + d) and x.minutes > 0
$$;

create function public._leave_schedule_digest(p_user uuid, p_start date, p_end date, p_half text)
returns text language sql stable security definer set search_path = '' as $$
  select md5(coalesce(jsonb_agg(to_jsonb(d) order by d.work_date)::text, '[]'))
  from public._scheduled_leave(p_user, p_start, p_end, p_half) d
$$;

create function public._consumed_leave_in_year(r public.leave_requests, yr int)
returns numeric language sql stable security definer set search_path = '' as $$
  select case
    when yr < extract(year from r.start_date) or yr > extract(year from r.end_date) then 0
    when r.status = 'approved' and extract(year from r.start_date) = extract(year from r.end_date) then r.days
    when r.status = 'approved' then (
      select case when not coalesce(bool_or(t.historical_estimate), false) and coalesce(sum(case when t.leave_session = 'full' then 1.0 else 0.5 end), 0) = r.days
             then coalesce(sum(case when t.leave_session = 'full' then 1.0 else 0.5 end)
                           filter (where extract(year from t.work_date) = yr), 0) end
      from public.leave_time_records t
      where t.leave_request_id = r.id and t.status = 'active' and t.leave_minutes > 0
        and t.work_date between r.start_date and r.end_date
    )
    else coalesce((select sum(s.days) from public._scheduled_leave(r.user_id,
           greatest(r.start_date, make_date(yr, 1, 1)),
           least(r.end_date, make_date(yr, 12, 31)), r.half) s), 0)
  end
$$;

create function public._check_leave_overlap(p_user uuid, p_start date, p_end date, p_half text, p_id uuid)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if exists (
    select 1 from public.leave_requests l
    where l.user_id = p_user and l.id is distinct from p_id and l.status in ('pending','approved')
      and l.start_date <= p_end and l.end_date >= p_start
      and not (l.half <> 'none' and p_half <> 'none' and l.start_date = p_start
               and l.end_date = p_end and l.half <> p_half)
  ) then raise exception 'This overlaps another pending or approved leave request.'; end if;
end $$;


create or replace function public._leave_balance(p_user uuid, p_year int)
returns table (type public.leave_type, allocated numeric, used numeric, pending numeric, remaining numeric)
language sql stable security definer set search_path = '' as $$
  select p.type,
         p.days_per_year,
         case when count(*) filter (where l.status = 'approved' and public._consumed_leave_in_year(l, p_year) is null) > 0 then null
              else coalesce(sum(public._consumed_leave_in_year(l, p_year)) filter (where l.status = 'approved'), 0) end,
         coalesce(sum(public._consumed_leave_in_year(l, p_year))
                  filter (where l.status = 'pending'), 0),
         case when p.days_per_year is null or count(*) filter (where l.status = 'approved' and public._consumed_leave_in_year(l, p_year) is null) > 0 then null
              else p.days_per_year
                   - coalesce(sum(public._consumed_leave_in_year(l, p_year))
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
    select case when count(*) filter (where public._consumed_leave_in_year(l, yr) is null) > 0 then null else coalesce(sum(public._consumed_leave_in_year(l, yr)), 0) end
      into used
    from public.leave_requests l
    where l.user_id = p_user and l.type = p_type and l.id is distinct from p_exclude
      and l.status in ('pending', 'approved');
    if used is null then
      raise exception 'Historical % leave in % needs reconciliation before additional leave can be booked.', p_type, yr;
    end if;
    select coalesce(sum(s.days),0) into addl from public._scheduled_leave(p_user,
      greatest(p_start, make_date(yr, 1, 1)), least(p_end, make_date(yr, 12, 31)), p_half) s;
    if used + addl > alloc then
      raise exception 'Not enough % leave in %: % day(s) left, % requested for that year.',
        p_type, yr, greatest(alloc - used, 0), addl;
    end if;
  end loop;
end $$;

create or replace function public.leave_before_write() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  needs_check boolean;
  submitting boolean;
  editing_pending boolean := false;
  today date := public.org_today();
begin
  new.updated_at := clock_timestamp();
  if char_length(new.reason) > 1000 and (tg_op = 'INSERT' or new.reason is distinct from old.reason) then
    raise exception 'Leave reason must be at most 1000 characters.';
  end if;
  if tg_op = 'UPDATE' and not public._routing_internal() and auth.uid() is not null
     and (new.id, new.user_id) is distinct from (old.id, old.user_id) then
    raise exception 'Leave request identity cannot be changed.';
  end if;
  submitting := new.status = 'pending' and (tg_op = 'INSERT' or old.status is distinct from 'pending');

  if tg_op = 'UPDATE' then
    if old.status = 'pending' and new.status = 'draft' then
      raise exception 'A submitted request cannot be turned back into a draft. Edit it within 30 minutes of submitting, or cancel it.';
    end if;
    editing_pending := old.status = 'pending' and new.status = 'pending' and not public._routing_internal()
      and (old.type, old.start_date, old.end_date, old.half, old.reason)
          is distinct from (new.type, new.start_date, new.end_date, new.half, new.reason);
    -- decided / cancelled requests are closed to their owner (defence in depth behind RLS)
    if auth.uid() is not null and not public._routing_internal()
       and old.status in ('approved', 'rejected', 'cancelled')
       and (old.type, old.start_date, old.end_date, old.half, old.reason)
           is distinct from (new.type, new.start_date, new.end_date, new.half, new.reason) then
      raise exception 'This leave request has already been %, so the editing window is closed.', old.status;
    end if;
    if editing_pending and auth.uid() is not null then
      -- OLD is the latest committed version (the row is locked by this UPDATE), and
      -- clock_timestamp() is the real time AFTER any wait for that lock.
      if old.user_id <> auth.uid() then
        raise exception 'Only the requester can edit this leave request.';
      end if;
      if old.decided_at is not null or old.edit_until is null or clock_timestamp() >= old.edit_until then
        raise exception 'The 30-minute editing window for this leave request has closed. You can cancel it instead.';
      end if;
    end if;
  end if;

  if auth.uid() is not null then
    if new.end_date < new.start_date then
      raise exception 'The Last Day cannot be earlier than the First Day.';
    end if;
    if (tg_op = 'INSERT' or submitting
        or (old.start_date, old.end_date) is distinct from (new.start_date, new.end_date))
       and new.status in ('draft', 'pending')
       and new.start_date < today
       and not (tg_op = 'UPDATE' and old.status = 'changes' and old.submitted_at is not null
                and (old.start_date, old.end_date) is not distinct from (new.start_date, new.end_date)) then
      raise exception 'Leave cannot start in the past. The earliest First Day is today (%).', today;
    end if;
    if (submitting or editing_pending) and coalesce(regexp_replace(new.reason, '[[:space:]]', '', 'g'), '') = '' then
      raise exception 'Please enter a reason for your leave.';
    end if;
  end if;

  if tg_op = 'INSERT' then
    new.decided_by := null; new.decided_at := null; new.decision_note := null;
  elsif auth.uid() = old.user_id and not public._routing_internal() then
    new.decided_by := old.decided_by; new.decided_at := old.decided_at; new.decision_note := old.decision_note;
  end if;

  if submitting then
    -- the route comes from the requester's role in the database, never from the client
    new.approval_route := public._approval_route(new.user_id);
    if auth.uid() is not null then
      perform public._require_approver(new.user_id, new.approval_route);
    end if;
    new.submitted_at      := case when tg_op = 'UPDATE' then coalesce(old.submitted_at, now()) else now() end;
    new.last_submitted_at := clock_timestamp();
    new.edit_until        := new.last_submitted_at + interval '30 minutes';
    new.decided_by := null; new.decided_at := null; new.decision_note := null;
  elsif tg_op = 'UPDATE' then
    -- owned by the workflow; only trusted re-routing may move a pending request.
    -- An ordinary edit never changes the submission timestamps or the deadline.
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

  if submitting or editing_pending then
    perform public._employee_work_lock(new.user_id, true);
    perform 1 from public.org_settings where id for share;
  end if;
  if auth.uid() = new.user_id and not public._has_personal_workflow(new.user_id) and (submitting or editing_pending) then
    raise exception 'This role cannot submit personal leave.';
  end if;
  if tg_op = 'INSERT' or submitting or editing_pending
     or (old.start_date, old.end_date, old.half) is distinct from (new.start_date, new.end_date, new.half) then
    if not isfinite(new.start_date) or not isfinite(new.end_date) or new.end_date - new.start_date > 400 then
      raise exception 'Choose a finite leave range of at most 401 calendar days.';
    end if;
    if new.half <> 'none' and new.start_date <> new.end_date then
      raise exception 'Half-day leave must be a single day.';
    end if;
    select coalesce(sum(s.days), 0) into new.days
    from public._scheduled_leave(new.user_id, new.start_date, new.end_date, new.half) s;
    if new.days = 0 then
      raise exception 'The selected dates or session have no scheduled working time.';
    end if;
    new.review_revision := gen_random_uuid();
    new.submitted_schedule_digest := public._leave_schedule_digest(new.user_id, new.start_date, new.end_date, new.half);
  else
    new.days := old.days;
    new.review_revision := old.review_revision;
    new.submitted_schedule_digest := old.submitted_schedule_digest;
  end if;

  -- balance + overlap: on submission and on every content change of a pending
  -- request (dates, type AND half-day session / amount)
  needs_check := new.status = 'pending'
    and (tg_op = 'INSERT' or old.status is distinct from 'pending'
         or old.start_date <> new.start_date or old.end_date <> new.end_date
         or editing_pending or old.type <> new.type or old.half <> new.half or old.days <> new.days);
  if needs_check then
    perform public._check_leave_overlap(new.user_id, new.start_date, new.end_date, new.half, new.id);
    -- excludes this request itself: no double reservation when editing
    perform public._assert_leave_balance(new.user_id, new.type, new.start_date, new.end_date, new.half, new.days, new.id);
  end if;
  return new;
end $$;

create or replace function public.sync_leave_time_records(p_leave uuid, p_historical boolean default false)
returns int
language plpgsql security definer set search_path = '' as $$
declare
  r   public.leave_requests;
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

  if not exists (select 1 from public.leave_time_records where leave_request_id = p_leave) then
    insert into public.leave_time_records
      (leave_request_id, user_id, work_date, leave_type, leave_session, leave_minutes, status, historical_estimate, approved_schedule)
    select r.id, r.user_id, d.work_date, r.type, case when r.half = 'none' then 'full' else r.half end,
           d.minutes, 'active', p_historical, d.schedule
    from public._scheduled_leave(r.user_id, r.start_date, r.end_date, r.half) d;
  end if;
  select count(*) into n from public.leave_time_records where leave_request_id = p_leave and status = 'active';

  -- Days covered by this request that still have earlier work entries -> conflicts.
  perform public._detect_leave_conflicts(p_leave);
  return n;
end $$;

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
begin
  select * into r from public.leave_requests where id = p_leave;
  if not found or r.status <> 'approved' then return 0; end if;

  for rec in
    select l.work_date, l.leave_session, l.approved_schedule,
           array_agg(t.id) as entry_ids
    from public.leave_time_records l
    join public.time_entries t
      on t.user_id = l.user_id and t.work_date = l.work_date
     and t.status in ('submitted', 'approved', 'changes', 'rejected', 'draft')
    where l.leave_request_id = p_leave and l.status = 'active'
    group by l.work_date, l.leave_session, l.approved_schedule
  loop
    s := coalesce(rec.approved_schedule, public.get_employee_work_schedule(r.user_id, rec.work_date));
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
    perform public._notify(r.user_id, 'conflict',
      format('Your approved %s leave overlaps logged work on %s day(s). Please resolve the conflict.', r.type, n), '/timesheet?tab=week');
    -- the requester's CURRENT assigned approver (never a retired route)
    perform public._notify_approvers(r.user_id, 'conflict',
      format('%s has %s day(s) where approved leave overlaps logged work. Review the conflict.', who, n), '/approvals?tab=conflicts');
  end if;
  return n;
end $$;

drop function public.decide_leave(uuid, text, text, jsonb);
create function public.decide_leave(p_id uuid, p_decision text, p_note text, p_expected uuid)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  owner uuid;
  r     public.leave_requests;
  route text;
  actor text;
  emp   text;
  label text;
  note  text := case when p_note ~ '[^[:space:]]' then btrim(p_note) end;
begin
  if char_length(note) > 500 then raise exception 'Decision note must be at most 500 characters.'; end if;
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_decision is null or p_decision not in ('approved','rejected','changes') then raise exception 'Invalid decision.'; end if;
  select user_id into owner from public.leave_requests where id = p_id;
  if not found then raise exception 'Leave request not found.'; end if;
  -- lock both profiles first so the reporting line cannot change mid-decision
  perform 1 from public.profiles where id in (owner, me) order by id for share;
  perform public._employee_work_lock(owner);
  select * into r from public.leave_requests where id = p_id for update;
  if r.user_id = me then raise exception 'You cannot decide your own leave request.'; end if;
  route := public._approval_route(r.user_id);
  if not public.can_decide_request(r.user_id, route) then
    raise exception '%', public._decide_refusal(r.user_id);
  end if;
  if r.status <> 'pending' then raise exception 'This request is no longer pending.'; end if;
  if p_expected is distinct from r.review_revision then
    raise exception 'This leave request changed. Refresh and review the latest version before deciding.';
  end if;
  if p_decision <> 'approved' and note is null then
    raise exception 'Please add a note so the employee knows why.';
  end if;

  if p_decision = 'approved' then
    if r.reason !~ '[^[:space:]]' or char_length(r.reason) > 1000 then
      raise exception 'The request needs a valid leave reason. Send it back for correction.';
    end if;
    perform 1 from public.org_settings where id for share;
    if (r.submitted_schedule_digest is not null
        and r.submitted_schedule_digest is distinct from
          public._leave_schedule_digest(r.user_id, r.start_date, r.end_date, r.half))
       or not exists (select 1 from public._scheduled_leave(r.user_id, r.start_date, r.end_date, r.half))
       or r.days is distinct from
          (select sum(d.days) from public._scheduled_leave(r.user_id, r.start_date, r.end_date, r.half) d) then
      raise exception 'The working schedule or holidays changed this request. Send it back for review and resubmission.';
    end if;
    perform public._check_leave_overlap(r.user_id, r.start_date, r.end_date, r.half, r.id);
    perform public._assert_leave_balance(r.user_id, r.type, r.start_date, r.end_date, r.half, r.days, r.id);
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

drop function public.decide_timesheet_day(uuid, date, text, text);
create function public.decide_timesheet_day(p_user uuid, p_date date, p_decision text, p_note text, p_expected uuid)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  s     public.daily_timesheets;
  route text;
  actor text;
  emp   text;
  label text;
  note  text := case when p_note ~ '[^[:space:]]' then btrim(p_note) end;
begin
  if char_length(note) > 500 then raise exception 'Decision note must be at most 500 characters.'; end if;
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_decision is null or p_decision not in ('approved', 'rejected', 'changes') then raise exception 'Invalid decision.'; end if;
  if p_user = me then raise exception 'You cannot review your own timesheet.'; end if;

  perform 1 from public.profiles where id in (p_user, me) order by id for share;
  perform public._employee_work_lock(p_user);
  select * into s from public.daily_timesheets where user_id = p_user and work_date = p_date for update;
  if not found or s.status <> 'submitted' then
    raise exception 'Nothing is waiting for review for this day.';
  end if;
  route := public._approval_route(p_user);
  if not public.can_decide_request(p_user, route) then
    raise exception '%', public._decide_refusal(p_user);
  end if;
  if p_expected is distinct from s.review_revision then
    raise exception 'This timesheet changed. Refresh and review the latest version before deciding.';
  end if;
  if p_decision = 'approved' and (
    exists (select 1 from public.time_leave_conflicts c where c.user_id = p_user and c.work_date = p_date and c.status = 'open')
    or exists (
      select 1 from public.leave_time_records l
      where l.user_id = p_user and l.work_date = p_date and l.status = 'active'
        and public._work_hits_booking(l)
        and not exists (select 1 from public.time_leave_conflicts c where c.leave_request_id = l.leave_request_id
          and c.work_date = p_date and c.status = 'resolved' and c.resolution_type = 'accepted'
          and c.resolved_by is not null and c.resolution_note ~ '[^[:space:]]')
    )
  ) then raise exception 'Resolve the work and leave conflict before approving this timesheet.'; end if;
  if p_decision <> 'approved' and note is null then
    raise exception 'Please add a note so the employee knows what to fix.';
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

create or replace function public.resolve_time_leave_conflict(p_id uuid, p_action text, p_note text default '')
returns void
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  owner uuid;
  c     public.time_leave_conflicts;
  note  text := case when p_note ~ '[^[:space:]]' then btrim(p_note) end;
begin
  if char_length(note) > 500 then raise exception 'Decision note must be at most 500 characters.'; end if;
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_action is null or p_action not in ('accepted', 'timesheet_corrected', 'other') then raise exception 'Invalid resolution.'; end if;
  select user_id into owner from public.time_leave_conflicts where id = p_id;
  if not found then raise exception 'Conflict not found.'; end if;
  perform 1 from public.profiles where id in (owner, me) order by id for share;
  perform public._employee_work_lock(owner);
  select * into c from public.time_leave_conflicts where id = p_id for update;
  if c.status <> 'open' then raise exception 'This conflict has already been resolved.'; end if;
  if c.user_id = me then raise exception 'You cannot resolve a conflict on your own timesheet.'; end if;
  if not public.can_decide_request(c.user_id, public._approval_route(c.user_id)) then
    raise exception 'Only the employee''s assigned approver can resolve this conflict.';
  end if;
  if note is null then raise exception 'Please add a note explaining how the conflict was resolved.'; end if;

  if (p_action <> 'accepted') and exists (
    select 1 from public.leave_time_records l where l.leave_request_id = c.leave_request_id
      and l.work_date = c.work_date and l.status = 'active' and public._work_hits_booking(l)
  ) then raise exception 'Work still overlaps approved leave. Correct the work or record an accepted exception.'; end if;

  update public.time_leave_conflicts
     set status = 'resolved', resolution_type = p_action, resolution_note = note,
         resolved_by = me, resolved_at = now(), updated_at = now()
   where id = p_id;

  perform public._notify(c.user_id, 'info',
    format('A work/leave conflict on %s was resolved by your approver. "%s"', c.work_date, note), '/timesheet?tab=week');
  perform public._audit('Conflict resolved', format('%s on %s (%s)', (select full_name from public.profiles where id = c.user_id), c.work_date, p_action));
end $$;

create or replace function public.decide_leave_cancellation(p_id uuid, p_decision text, p_note text default '')
returns void
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  owner uuid;
  cr    public.leave_cancellation_requests;
  r     public.leave_requests;
  route text;
  actor text;
  emp   text;
  note  text := case when p_note ~ '[^[:space:]]' then btrim(p_note) end;
begin
  if char_length(note) > 500 then raise exception 'Decision note must be at most 500 characters.'; end if;
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_decision is null or p_decision not in ('approved', 'rejected') then raise exception 'Invalid decision.'; end if;
  select requested_by into owner from public.leave_cancellation_requests where id = p_id;
  if not found then raise exception 'Cancellation request not found.'; end if;
  perform 1 from public.profiles where id in (owner, me) order by id for share;
  perform public._employee_work_lock(owner);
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
returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  me     uuid := auth.uid();
  r      public.leave_requests;
  today  date := public.org_today();
  route  text;
  reason text := case when p_reason ~ '[^[:space:]]' then btrim(p_reason) end;
  who    text;
  new_id uuid;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not public._has_personal_workflow(me) then
    raise exception 'The CEO does not have personal leave, so there is nothing to cancel.';
  end if;
  perform public._employee_work_lock(me);
  select * into r from public.leave_requests where id = p_leave for update;
  if not found or r.user_id <> me then raise exception 'Leave request not found.'; end if;
  if r.status <> 'approved' then raise exception 'Only approved leave can have a cancellation request.'; end if;
  if r.start_date <= today then
    raise exception 'This leave has already started. Approved leave can only be cancelled in advance — please contact HR for past or in-progress leave.';
  end if;
  if char_length(reason) > 1000 then raise exception 'Cancellation reason must be at most 1000 characters.'; end if;
  if reason is null then raise exception 'Please give a reason for cancelling this leave.'; end if;
  if exists (select 1 from public.leave_cancellation_requests where leave_request_id = p_leave and status = 'pending') then
    raise exception 'A cancellation request for this leave is already waiting for a decision.';
  end if;

  -- the CURRENT hierarchy decides, not the route the leave had when approved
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
  appr  uuid;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not public._has_personal_workflow(me) then
    raise exception 'The % role does not have a personal timesheet.', public._role_label(public.me_role());
  end if;
  if not exists (select 1 from public.profiles where id = me and tracks_time) then
    raise exception 'Time tracking is not switched on for your account.';
  end if;

  perform public._employee_work_lock(me);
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
               and (task !~ '[^[:space:]]' or description !~ '[^[:space:]]'
                 or char_length(task) > 200 or char_length(description) > 1000 or break_min > 600)) then
    raise exception 'Every entry needs a task and a work description before the timesheet can be submitted.';
  end if;

  route := public._approval_route(me);
  perform public._require_approver(me, route);

  perform set_config('app.ts_internal', 'on', true);
  update public.daily_timesheets
     set status            = 'submitted',
         approval_route    = route,
         submitted_at      = coalesce(submitted_at, now()),
         last_submitted_at = clock_timestamp(),
         edit_until        = clock_timestamp() + interval '30 minutes',
         review_revision   = gen_random_uuid(),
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

  perform public._employee_work_lock(case when tg_op = 'DELETE' then old.user_id else new.user_id end, true);
  if tg_op <> 'DELETE' and not exists (
      select 1 from public.profiles where id = new.user_id and active and tracks_time
    ) then raise exception 'Time tracking is not switched on for your account.'; end if;

  if tg_op = 'DELETE' then
    select * into s from public.daily_timesheets
     where user_id = old.user_id and work_date = old.work_date for update;
    if found then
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
  if coalesce(new.task, '') !~ '[^[:space:]]' then raise exception 'Task is required.'; end if;
  if coalesce(new.description, '') !~ '[^[:space:]]' then raise exception 'Work description is required.'; end if;
  if new.break_min is null or new.break_min < 0 then raise exception 'Break must be 0 minutes or more.'; end if;

  if char_length(new.task) > 200 then raise exception 'Task must be at most 200 characters.'; end if;
  if char_length(new.description) > 1000 then raise exception 'Description must be at most 1000 characters.'; end if;
  if new.break_min > 600 then raise exception 'Break must be at most 600 minutes.'; end if;
  if exists (select 1 from public.time_entries t where t.user_id = new.user_id and t.work_date = new.work_date
             and t.id is distinct from new.id and t.start_time < new.end_time and t.end_time > new.start_time) then
    raise exception 'This time overlaps another entry on the same day.';
  end if;

  if (tg_op = 'INSERT' or new.project_id is distinct from old.project_id)
     and not public._can_log_to_project(new.user_id, new.project_id) then
    raise exception 'You are not assigned to this project (or it is archived). Ask the project manager to add you to the project team.';
  end if;

  -- Conflict guard: you cannot ADD or MOVE work into a session you have
  -- approved leave for. Non-overlapping work (e.g. afternoon work on a morning
  -- half-day) is allowed. Resolving existing conflicts uses the dedicated
  -- cancellation / correction workflow — ordinary employees never unlock here.
  for lr in
    select leave_session, approved_schedule from public.leave_time_records
    where user_id = new.user_id and work_date = new.work_date and status = 'active'
  loop
    sch := coalesce(lr.approved_schedule, public.get_employee_work_schedule(new.user_id, new.work_date));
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

create or replace function public.timesheet_day_editable(p_user uuid, p_date date) returns boolean
language sql volatile security definer set search_path = '' as $$
  select coalesce(
    p_user = auth.uid() and public.is_member() and public._has_personal_workflow(p_user)
    and exists (select 1 from public.profiles p where p.id = p_user and p.tracks_time) and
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

create or replace function public.team_leave_clash(p_start date, p_end date, p_half text default 'none')
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  me_mgr uuid;
  empty  jsonb := jsonb_build_object('affected', 0, 'approved', 0, 'pending', 0, 'members', '[]'::jsonb);
  res    jsonb;
begin
  if auth.uid() is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not public._has_personal_workflow(auth.uid()) then return empty; end if;
  if p_end < p_start then return empty; end if;
  if p_end - p_start > 400 then raise exception 'Date range is too long.'; end if;
  select manager_id into me_mgr from public.profiles where id = auth.uid();

  with team as (
    select p.id, p.full_name from public.profiles p
    where p.active and p.id <> auth.uid()
      and p.manager_id is not distinct from me_mgr and me_mgr is not null
  ),
  ov as (
    select t.id, t.full_name, l.status, l.start_date, l.end_date, l.half
    from team t
    join public.leave_requests l on l.user_id = t.id
     and l.status in ('pending', 'approved')
     and l.start_date <= p_end and l.end_date >= p_start
     and not (p_half <> 'none' and l.half <> 'none'
              and l.start_date = p_start and l.end_date = p_end and p_start = p_end and l.half <> p_half)
  )
  select jsonb_build_object(
    'affected', count(distinct id),
    'approved', count(distinct id) filter (where status = 'approved'),
    'pending',  count(distinct id) filter (where status = 'pending'),
    'members',  coalesce(jsonb_agg(jsonb_build_object(
                   'name', full_name, 'status', status, 'start_date', start_date, 'end_date', end_date,
                   'half', case when half = 'none' then null else half end) order by start_date), '[]'::jsonb)
  ) into res from ov;
  return coalesce(res, empty);
end $$;

create or replace function public.project_hours()
returns table (project_id uuid, approved_hours numeric, pending_hours numeric)
language sql stable security definer set search_path = '' as $$
  select t.project_id,
         coalesce(sum(extract(epoch from (t.end_time - t.start_time)) / 3600 - t.break_min / 60.0)
                  filter (where t.status = 'approved'), 0),
         coalesce(sum(extract(epoch from (t.end_time - t.start_time)) / 3600 - t.break_min / 60.0)
                  filter (where t.status = 'submitted'), 0)
  from public.time_entries t
  join public.projects p on p.id = t.project_id
  where public.is_member() and (
    public.is_role('hr', 'chro', 'ceo')
    or (public.is_role('pm') and p.pm_id = auth.uid())
    or t.user_id = auth.uid()
    or public.manages(t.user_id)
  )
  group by t.project_id
$$;

create or replace function public.save_leave_policies(p_policies jsonb) returns void
language plpgsql security definer set search_path = '' as $$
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
  if jsonb_array_length(p_policies) <> policy_count or exists (
    select 1
    from jsonb_to_recordset(p_policies) as p(type public.leave_type, days_per_year numeric, note text, unlimited boolean)
    where p.type is null or p.unlimited is null
      or (p.unlimited and p.days_per_year is not null)
      or (not p.unlimited and (p.days_per_year is null or p.days_per_year not between 0 and 365))
      or p.note is null or length(p.note) > 300
  ) then
    raise exception 'Enter a valid allowance and note for every leave type.';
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


create function public._work_hits_booking(l public.leave_time_records)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.time_entries t
    where t.user_id = l.user_id and t.work_date = l.work_date
      and public._entry_hits_leave((extract(epoch from t.start_time) / 60)::int,
        (extract(epoch from t.end_time) / 60)::int, l.leave_session,
        coalesce(l.approved_schedule, public.get_employee_work_schedule(l.user_id, l.work_date))))
$$;

create function public._bump_timesheet_revision()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op <> 'UPDATE' or
     (new.project_id, new.task, new.description, new.start_time, new.end_time, new.break_min)
       is distinct from (old.project_id, old.task, old.description, old.start_time, old.end_time, old.break_min) then
    update public.daily_timesheets s set review_revision = gen_random_uuid()
      where s.user_id = coalesce(new.user_id, old.user_id) and s.work_date = coalesce(new.work_date, old.work_date);
  end if;
  return null;
end $$;

create trigger time_entries_review_revision after insert or update or delete on public.time_entries
for each row execute function public._bump_timesheet_revision();

-- A single snapshot carries both the version and every entry it represents.
create function public.timesheet_review_content(p_sheets uuid[])
returns table (request_id uuid, review_revision uuid, entries jsonb)
language sql stable security invoker set search_path = '' as $$
  select s.id, s.review_revision,
     coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'task', t.task, 'description', t.description,
        'start_time', t.start_time, 'end_time', t.end_time, 'break_min', t.break_min,
        'project', jsonb_build_object('code', p.code, 'name', p.name)) order by t.start_time, t.id)
       filter (where t.id is not null), '[]'::jsonb)
  from public.daily_timesheets s
  left join public.time_entries t on t.user_id = s.user_id and t.work_date = s.work_date
  left join public.projects p on p.id = t.project_id
  where s.id = any(p_sheets) and s.status = 'submitted'
    and public.can_decide_leave(s.user_id)
  group by s.id, s.review_revision
$$;

-- Validate changed fields while leaving legacy rows and status-only updates intact.
create function public._qa_validate_fields()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  case tg_table_name
    when 'projects' then
      if (tg_op = 'INSERT' or (new.name, new.description) is distinct from (old.name, old.description))
         and (new.name !~ '[^[:space:]]' or char_length(new.name) > 120 or char_length(new.description) > 1000)
      then raise exception 'Enter a project name (120 characters) and description (1000 characters or fewer).'; end if;
      if (tg_op = 'INSERT' or (new.start_date, new.deadline) is distinct from (old.start_date, old.deadline))
         and (new.deadline < new.start_date or not isfinite(new.start_date) or not isfinite(new.deadline))
      then raise exception 'Enter valid project dates with the deadline on or after the start date.'; end if;
      if new.planned_hours = 'NaN'::numeric or new.prior_hours = 'NaN'::numeric
      then raise exception 'Project hours must be finite.'; end if;
    when 'org_settings' then
      if new.org_name is distinct from old.org_name and (new.org_name !~ '[^[:space:]]' or char_length(new.org_name) > 120)
      then raise exception 'Enter an organisation name of at most 120 characters.'; end if;
      if new.timezone is distinct from old.timezone and not exists (select 1 from pg_timezone_names z where z.name = new.timezone)
      then raise exception 'Enter a valid organisation time zone.'; end if;
    when 'profiles' then
      if tg_op = 'UPDATE' and (new.role, new.active, new.tracks_time, new.manager_id)
          is distinct from (old.role, old.active, old.tracks_time, old.manager_id) then
        perform public._employee_work_lock(new.id, true);
      end if;
      if (tg_op = 'INSERT' or (new.full_name, new.emp_no, new.department, new.team, new.position)
        is distinct from (old.full_name, old.emp_no, old.department, old.team, old.position))
        and (new.full_name !~ '[^[:space:]]' or char_length(new.full_name) > 120 or char_length(new.emp_no) > 40
          or char_length(new.department) > 120 or char_length(new.team) > 120 or char_length(new.position) > 120)
      then raise exception 'Check required name and profile field lengths.'; end if;
    when 'holidays' then
      perform 1 from public.org_settings where id for update;
      if tg_op = 'DELETE' then return old; end if;
      if new.name !~ '[^[:space:]]' or char_length(new.name) > 120 or not isfinite(new.holiday_date)
      then raise exception 'Enter a valid holiday date and name (at most 120 characters).'; end if;
  end case;
  return new;
end $$;

create trigger qa_project_fields before insert or update on public.projects for each row execute function public._qa_validate_fields();
create trigger qa_organisation_fields before update on public.org_settings for each row execute function public._qa_validate_fields();
create trigger a_qa_profile_fields before insert or update on public.profiles for each row execute function public._qa_validate_fields();
create trigger qa_holiday_fields before insert or update or delete on public.holidays for each row execute function public._qa_validate_fields();

revoke all on function public._employee_work_lock(uuid, boolean), public._scheduled_leave(uuid,date,date,text),
  public._consumed_leave_in_year(public.leave_requests,int), public._check_leave_overlap(uuid,date,date,text,uuid),
  public._work_hits_booking(public.leave_time_records), public._bump_timesheet_revision(), public._qa_validate_fields()
  from public, anon, authenticated;
revoke all on function public.decide_leave(uuid,text,text,uuid), public.decide_timesheet_day(uuid,date,text,text,uuid),
  public.timesheet_review_content(uuid[]) from public, anon;
grant execute on function public.decide_leave(uuid,text,text,uuid), public.decide_timesheet_day(uuid,date,text,text,uuid),
  public.timesheet_review_content(uuid[]) to authenticated;

create or replace function public.cancel_leave(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  r public.leave_requests;
  who text;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  perform public._employee_work_lock(me);
  select * into r from public.leave_requests where id = p_id and user_id = me for update;
  if not found then raise exception 'Leave request not found.'; end if;
  if r.status = 'approved' then
    raise exception 'Approved leave cannot be cancelled directly. Request a cancellation instead.';
  end if;
  if r.status not in ('draft','pending','changes') then raise exception 'This request cannot be cancelled.'; end if;
  update public.leave_requests set status = 'cancelled' where id = p_id;
  perform public._log_leave(p_id, me, 'Cancelled', r.status::text, 'cancelled');
  select full_name into who from public.profiles where id = me;
  if r.status = 'pending' then
    perform public._notify_approvers(me, 'info',
      format('%s cancelled %s leave (%s to %s).', who, r.type, r.start_date, r.end_date), '/approvals');
  end if;
  perform public._audit('Leave cancelled', format('%s — %s %s to %s', who, r.type, r.start_date, r.end_date));
end $$;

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
  if me is null or not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can change working schedules.';
  end if;
  perform public._employee_work_lock(p_user);
  if not isfinite(p_effective_from) or char_length(p_note) > 300 then
    raise exception 'Enter a valid effective date and a note of at most 300 characters.';
  end if;
  if not exists (select 1 from public.profiles where id = p_user and active and role not in ('ceo', 'admin')) then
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
  if me is null or not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can change working schedules.';
  end if;
  select * into rec from public.employee_work_schedules where id = p_id;
  if not found then raise exception 'Schedule override not found.'; end if;
  perform public._employee_work_lock(rec.user_id);
  delete from public.employee_work_schedules where id = p_id;
  select full_name into who from public.profiles where id = rec.user_id;
  perform public._audit('Employee schedule removed', format('%s — from %s', who, rec.effective_from));
end $$;

create or replace function public.team_availability(p_date date)
returns table (
  user_id uuid, working_minutes int, leave_minutes int, available_minutes int,
  full_leave boolean, am_leave boolean, pm_leave boolean,
  holiday boolean, non_working boolean, pending_leave boolean, open_conflict boolean
)
language plpgsql stable security definer set search_path = '' as $$
declare
  me       uuid := auth.uid();
  sees_all boolean := public.is_role('hr', 'chro', 'ceo');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  return query
  select p.id,
         public.employee_working_minutes(p.id, p_date),
         public.employee_leave_minutes(p.id, p_date),
         public.employee_available_minutes(p.id, p_date),
         (exists (select 1 from public.leave_time_records r where r.user_id = p.id and r.work_date = p_date
                   and r.status = 'active' and r.leave_session = 'full')
          or (public.employee_working_minutes(p.id, p_date) > 0 and public.employee_available_minutes(p.id, p_date) = 0)),
         exists (select 1 from public.leave_time_records r where r.user_id = p.id and r.work_date = p_date and r.status = 'active' and r.leave_session = 'AM'),
         exists (select 1 from public.leave_time_records r where r.user_id = p.id and r.work_date = p_date and r.status = 'active' and r.leave_session = 'PM'),
         exists (select 1 from public.holidays h where h.holiday_date = p_date),
         not (extract(isodow from p_date)::smallint = any ((public.get_employee_work_schedule(p.id, p_date)).work_days)),
         exists (select 1 from public.leave_requests l where l.user_id = p.id and l.status = 'pending' and l.start_date <= p_date and l.end_date >= p_date),
         exists (select 1 from public.time_leave_conflicts c where c.user_id = p.id and c.work_date = p_date and c.status = 'open')
  from public.profiles p
  where p.active and public._has_personal_workflow(p.id) and (
        sees_all
     or p.id = me
     or public._assigned_approver(p.id) = me)
  order by p.full_name;
end $$;

create or replace function public.org_overview(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  today date := public.org_today();
  res   jsonb;
begin
  if not public.is_role('hr', 'chro', 'ceo') then raise exception 'Not allowed.'; end if;
  with availability as (
    select * from public.team_availability(today)
    where working_minutes > 0
  ),
  away as (select user_id from availability where full_leave),
  hours as (
    select t.project_id,
           sum(extract(epoch from (t.end_time - t.start_time)) / 3600 - t.break_min / 60.0) as h
    from public.time_entries t where t.status = 'approved' group by t.project_id
  )
  select jsonb_build_object(
    'active_employees', (select count(*) from public.profiles where active),
     'away_today', (select count(*) from away),
    'partial_today', (select count(*) from availability where not full_leave and (am_leave or pm_leave)),
    'available_minutes_today', (select coalesce(sum(available_minutes), 0) from availability),
    'by_department', coalesce((
      select jsonb_agg(jsonb_build_object('department', d, 'headcount', n, 'away_today', a) order by n desc, d)
      from (select coalesce(nullif(btrim(p.department), ''), 'Unassigned') as d, count(*) as n,
                   count(*) filter (where p.id in (select user_id from away)) as a
            from public.profiles p where p.active group by 1) x), '[]'::jsonb),
    'by_role', coalesce((
      select jsonb_object_agg(role, n) from (select role, count(*) as n from public.profiles where active group by role) r), '{}'::jsonb),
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

create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  dom     text;
  allowed boolean := false;
begin
  select allowed_email_domain into dom from public.org_settings;
  if dom is not null and dom <> '' and lower(split_part(new.email, '@', 2)) <> lower(dom) then
    update public.signup_provisioning_allowance
       set used_at = now()
     where email = lower(btrim(new.email)) and used_at is null and expires_at > now()
    returning true into allowed;
    if not coalesce(allowed, false) then
      raise exception 'Sign-ups are limited to @% email addresses.', dom;
    end if;
    insert into public.audit_logs(actor_name, action, detail)
    values ('Database operator', 'Sign-up domain exception used',
            format('%s signed up outside @%s under an operator allowance (account starts as Employee)', lower(new.email), dom));
  end if;
  insert into public.profiles(id, email, full_name, role, active)
  values (new.id, new.email,
          coalesce(nullif(btrim(new.raw_user_meta_data ->> 'full_name'), ''), split_part(new.email, '@', 1)),
          'employee', not coalesce((to_jsonb(new) -> 'raw_app_meta_data' ->> 'stl_staged') = 'true', false));
  return new;
end $$;


create function public.admin_account_email_exists(p_email text)
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_active_admin() then raise exception 'Not allowed.'; end if;
  return exists (select 1 from public.profiles p where lower(btrim(p.email)) = lower(btrim(p_email)));
end $$;

-- Auth creates the profile inactive. Profile activation and the audit record
-- commit together. A failed call leaves a recoverable disabled account.
create function public.admin_finish_account(p_profile uuid, p_account jsonb)
returns void language plpgsql security invoker set search_path = '' as $$
begin
  if not public.is_active_admin() then raise exception 'Not allowed.'; end if;
  update public.profiles
  set full_name = p_account->>'full_name', emp_no = p_account->>'emp_no',
      department = p_account->>'department', team = p_account->>'team', position = p_account->>'position',
      role = (p_account->>'role')::public.app_role, manager_id = (p_account->>'manager_id')::uuid,
      tracks_time = (p_account->>'tracks_time')::boolean, active = true
  where id = p_profile and not active;
  if not found then raise exception 'The inactive profile could not be found. Refresh People Management.'; end if;
  perform public.admin_record_account_created(p_profile);
end $$;

create function public.week_work_capacity(p_user uuid, p_start date, p_end date)
returns table (scheduled int, leave_minutes int, available int)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_member() or not (p_user = auth.uid() or public.manages(p_user)) then raise exception 'Not allowed.'; end if;
  if not isfinite(p_start) or not isfinite(p_end) or p_end - p_start not between 0 and 6 then
    raise exception 'Choose up to seven calendar days.';
  end if;
  return query
    select coalesce(sum(public.employee_working_minutes(p_user, p_start + d)),0)::int,
           coalesce(sum(public.employee_leave_minutes(p_user, p_start + d)),0)::int,
           coalesce(sum(public.employee_available_minutes(p_user, p_start + d)),0)::int
    from generate_series(0, p_end - p_start) d;
end $$;

create function public.preview_leave(p_type public.leave_type, p_start date, p_end date, p_half text, p_edit uuid)
returns table (leave_year int, allocated numeric, used numeric, pending numeric, requested numeric, remaining numeric)
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := auth.uid();
begin
  if not public.is_member() or not public._has_personal_workflow(me) then raise exception 'Not allowed.'; end if;
  if p_start is null or p_end is null or not isfinite(p_start) or not isfinite(p_end)
     or p_end - p_start not between 0 and 400 or p_half not in ('none', 'AM', 'PM')
     or p_half is null or (p_half <> 'none' and p_start <> p_end) then
    raise exception 'Choose a valid leave date range and session.';
  end if;
  return query
    select yr, b.allocated, b.used, b.pending - booked.days, new_leave.days,
           b.remaining + booked.days - new_leave.days
    from generate_series(extract(year from p_start)::int, extract(year from p_end)::int) yr
    cross join lateral public._leave_balance(me, yr) b
    cross join lateral (select coalesce(sum(s.days),0) as days
      from public._scheduled_leave(me, greatest(p_start, make_date(yr, 1, 1)),
        least(p_end, make_date(yr, 12, 31)), p_half) s) new_leave
    cross join lateral (select coalesce((select public._consumed_leave_in_year(l, yr)
        from public.leave_requests l where l.id = p_edit and l.user_id = me and l.type = p_type and l.status = 'pending'), 0) as days) booked
    where b.type = p_type
    order by yr;
end $$;

revoke update on public.leave_policies from authenticated, anon;

revoke all on function public._leave_schedule_digest(uuid,date,date,text) from public, anon, authenticated;
revoke all on function public.admin_account_email_exists(text), public.admin_finish_account(uuid,jsonb),
  public.week_work_capacity(uuid,date,date), public.preview_leave(public.leave_type,date,date,text,uuid) from public, anon;
grant execute on function public.admin_account_email_exists(text), public.admin_finish_account(uuid,jsonb),
  public.week_work_capacity(uuid,date,date), public.preview_leave(public.leave_type,date,date,text,uuid) to authenticated;


create or replace function public.employee_available_minutes(p_user uuid, p_date date)
returns int language sql stable security definer set search_path = '' as $$
  select case when exists (
    select 1 from public.leave_time_records l
    where l.user_id = p_user and l.work_date = p_date and l.status = 'active'
    having bool_or(l.leave_session = 'full') or (bool_or(l.leave_session = 'AM') and bool_or(l.leave_session = 'PM'))
  ) then 0 else greatest(0, public.employee_working_minutes(p_user, p_date) - public.employee_leave_minutes(p_user, p_date)) end
$$;

-- Staff need names for their current approver and their own historical decisions.
-- Other roles retain the directory scope required by existing screens.
create function public._can_read_profile(p_id uuid)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare me uuid := auth.uid();
begin
  if p_id = me then return true; end if;
  if not public.is_member() then return false; end if;
  if not public.is_role('employee', 'leader') then return true; end if;
  return exists (select 1 from public.profiles p where p.id = me and p.manager_id = p_id)
      or exists (select 1 from public.leave_requests l where l.user_id = me and l.decided_by = p_id)
      or exists (select 1 from public.timesheet_reviews r where r.user_id = me and r.actor_id = p_id)
      or exists (select 1 from public.daily_timesheets s where s.user_id = me and s.reviewed_by = p_id);
end $$;
revoke all on function public._can_read_profile(uuid) from public, anon;
grant execute on function public._can_read_profile(uuid) to authenticated;
drop policy profiles_read on public.profiles;
create policy profiles_read on public.profiles for select to authenticated using (public._can_read_profile(id));

commit;
