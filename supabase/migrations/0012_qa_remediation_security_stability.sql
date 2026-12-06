-- =====================================================================
-- 0012 — QA Remediation, Security Hardening & System Stability (UPDATE 0012)
--
-- PREREQUISITES
--   * 0001 … 0011 applied (0011 = 0011_qa_validation_integrity.sql).
--     This file STOPS, changing nothing, if 0011 is missing or if 0012
--     has already been applied.
--   * Take a backup and run supabase/tests/verify_0012_supabase.sql first
--     (read-only). Rehearse on a staging copy before production.
--
-- One transaction: it either all applies or nothing changes.
-- Never edits 0001–0011. No table is dropped, no row is deleted or rewritten,
-- no approved leave or timesheet is recalculated, and no account is changed.
--
-- WHAT CHANGES
--   1. Projects (BUG-001 / STLA-095…098). Installations that applied
--      0006_five_day_timesheet_lock_project_dashboard.sql restrict project
--      reads with can_read_project(id). That function looks the project up
--      by id, so during INSERT … RETURNING (what the app's "Create project"
--      does) the new row is not yet visible to it and the insert fails with
--      "new row violates row-level security policy". The read policy now
--      also accepts the row's own pm_id directly. can_read_project() also
--      still named the retired Leadership role, so the CHRO and the CEO
--      (who have the Projects menu) saw no projects; they are now included
--      alongside HR, as Leadership was mapped to CHRO / CEO in 0009.
--      Installations WITHOUT that 0006 file keep their existing policy
--      (every member reads projects) unchanged.
--   2. Historical employee-schedule corrections (BUG-002 / STLA-093).
--      set_employee_schedule() gains p_ack_historical. An effective date
--      before today (organisation time zone) now requires the explicit
--      acknowledgement AND a reason of at least 10 characters, in the
--      database. The audit entry records the previous and new schedule,
--      the effective date, the reason and the "historical correction"
--      classification. Future changes are unaffected.
--   3. Historical holiday changes (same gap). Adding or removing a holiday
--      on a past date now goes through add_holiday() / remove_holiday(),
--      which require the acknowledgement and a reason and audit them.
--      Direct table writes for past dates are refused; future holidays
--      work exactly as before.
--   4. Leave-policy audit (BUG-003 follow-up): entries now show the previous
--      and new allowance, and unchanged leave types are no longer logged on
--      every save. (No permission change was needed: HR / CHRO saves work.)
--   5. Legacy five-day RPCs that the application no longer uses
--      (timesheet_calendar, team_frozen_days, reopen_timesheet_day) are no
--      longer callable by signed-in users. timesheet_calendar exposed a
--      person's leave and hours to the System Administrator, contrary to the
--      update 0010 policy; reopen_timesheet_day wrote "reopened" records
--      that no longer had any effect. Nothing is dropped.
-- =====================================================================

begin;

-- =====================================================================
-- 0. Pre-flight
-- =====================================================================
do $pre$
begin
  if to_regclass('public.leave_consumption') is null
     or to_regprocedure('public.decide_leave(uuid,text,text,integer)') is null then
    raise exception 'UPDATE 0012 STOPPED — nothing was changed. Apply 0011_qa_validation_integrity.sql first.';
  end if;
  if to_regprocedure('public.remove_holiday(uuid,text,boolean)') is not null then
    raise exception 'UPDATE 0012 STOPPED — nothing was changed. 0012 has already been applied to this database.';
  end if;
end $pre$;

-- Shared rule for the reason of a historical correction (BUG-002).
create or replace function public._require_correction_reason(p_reason text)
returns text language plpgsql immutable set search_path = '' as $$
declare r text := btrim(coalesce(p_reason, ''));
begin
  if r = '' then
    raise exception 'A historical correction needs a reason. Explain what was wrong and why it is being corrected. Nothing was saved.';
  end if;
  if char_length(r) < 10 then
    raise exception 'Give a meaningful reason for this historical correction (at least 10 characters; % entered). Nothing was saved.', char_length(r);
  end if;
  if char_length(r) > 300 then
    raise exception 'The reason must be 300 characters or fewer (% entered). Nothing was saved.', char_length(r);
  end if;
  return r;
end $$;
revoke all on function public._require_correction_reason(text) from public, anon;
grant execute on function public._require_correction_reason(text) to authenticated;

-- =====================================================================
-- 1. Projects: creation by the PM, CHRO / CEO visibility (BUG-001)
-- =====================================================================
-- Only installations that applied 0006_five_day have can_read_project(). Same rule,
-- with the retired Leadership role replaced by the roles it was mapped to in 0009
-- (CHRO, CEO). HR and the System Administrator are unchanged.
do $crp$
begin
  if to_regprocedure('public.can_read_project(uuid)') is null then
    raise notice 'UPDATE 0012: can_read_project() not present (0006_five_day not applied) — nothing to correct.';
    return;
  end if;
  execute $f$
    create or replace function public.can_read_project(p_project uuid) returns boolean
    language sql stable security definer set search_path = '' as $b$
      select coalesce(public.is_member() and (
           public.is_role('hr', 'chro', 'ceo', 'admin')
        or exists (select 1 from public.projects p where p.id = p_project and p.pm_id = auth.uid())
        or exists (select 1 from public.project_members m where m.project_id = p_project and m.employee_id = auth.uid())
        or exists (select 1 from public.time_entries t where t.project_id = p_project and t.user_id = auth.uid())
        or exists (select 1 from public.time_entries t join public.profiles e on e.id = t.user_id
                   where t.project_id = p_project and e.manager_id = auth.uid())), false)
    $b$ $f$;
  revoke all on function public.can_read_project(uuid) from public, anon;
  grant execute on function public.can_read_project(uuid) to authenticated;
end $crp$;

do $proj$
declare expr text;
begin
  select pg_get_expr(polqual, polrelid) into expr
    from pg_policy where polrelid = 'public.projects'::regclass and polname = 'projects_read';
  if expr is not null and expr ~ 'can_read_project' then
    drop policy projects_read on public.projects;
    -- pm_id = auth.uid() is checked on the row itself, so INSERT … RETURNING sees
    -- the project its own PM has just created (the lookup inside can_read_project
    -- cannot see a row the same statement is inserting).
    create policy projects_read on public.projects for select to authenticated
      using (public.is_member() and (pm_id = auth.uid() or public.can_read_project(id)));
    raise notice 'UPDATE 0012: projects_read corrected (project managers can create projects; CHRO / CEO can read projects).';
  else
    raise notice 'UPDATE 0012: projects_read left unchanged (%).', coalesce(expr, 'no policy found');
  end if;
end $proj$;

-- =====================================================================
-- 2. Employee working schedules: historical corrections (BUG-002)
-- =====================================================================
create or replace function public._schedule_text(p_days smallint[], p_ds int, p_bs int, p_be int, p_de int)
returns text language sql immutable set search_path = '' as $$
  select format('days %s, %s–%s, break %s–%s',
    array_to_string(p_days, ','),
    lpad((p_ds / 60)::text, 2, '0') || ':' || lpad((p_ds % 60)::text, 2, '0'),
    lpad((p_de / 60)::text, 2, '0') || ':' || lpad((p_de % 60)::text, 2, '0'),
    lpad((p_bs / 60)::text, 2, '0') || ':' || lpad((p_bs % 60)::text, 2, '0'),
    lpad((p_be / 60)::text, 2, '0') || ':' || lpad((p_be % 60)::text, 2, '0'))
$$;
revoke all on function public._schedule_text(smallint[], int, int, int, int) from public, anon;

drop function public.set_employee_schedule(uuid, date, smallint[], integer, integer, integer, integer, text);

create function public.set_employee_schedule(
  p_user uuid, p_effective_from date, p_work_days smallint[], p_day_start integer, p_break_start integer,
  p_break_end integer, p_day_end integer, p_note text default '', p_ack_historical boolean default false)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  me     uuid := auth.uid();
  new_id uuid;
  target public.profiles;
  hist   boolean;
  note   text := btrim(coalesce(p_note, ''));
  prev   public.work_schedule;
  same   public.employee_work_schedules;
  before_txt text;
begin
  if me is null or not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can change working schedules.';
  end if;
  select * into target from public.profiles where id = p_user;
  if not found or not target.active then
    raise exception 'Employee not found or inactive.';
  end if;
  if public._is_exempt_role(target.role) then
    raise exception 'The % has no personal timesheet or leave, so a personal working schedule cannot be assigned.', public._role_label(target.role);
  end if;
  if p_effective_from is null then raise exception 'Choose an effective date.'; end if;
  perform public._check_text('The note', note, 300);

  -- "today" in the organisation's time zone (org_today), the same date the app shows
  hist := p_effective_from < public.org_today();
  if hist then
    if not coalesce(p_ack_historical, false) then
      raise exception '% is in the past, so this is a historical correction. Review the impact, tick "This is a historical correction" and give a reason. Nothing was saved.', p_effective_from;
    end if;
    note := public._require_correction_reason(note);
  end if;

  -- what applied on that date before this change (for the audit trail)
  prev := public.get_employee_work_schedule(p_user, p_effective_from);
  select * into same from public.employee_work_schedules where user_id = p_user and effective_from = p_effective_from;
  before_txt := case
    when same.id is not null then 'override ' || public._schedule_text(same.work_days, same.day_start_min, same.break_start_min, same.break_end_min, same.day_end_min)
    else case when prev.is_override then 'earlier override ' else 'company default ' end
         || public._schedule_text(prev.work_days, prev.day_start_min, prev.break_start_min, prev.break_end_min, prev.day_end_min)
  end;

  insert into public.employee_work_schedules
    (user_id, effective_from, work_days, day_start_min, break_start_min, break_end_min, day_end_min, note, created_by)
  values (p_user, p_effective_from, p_work_days, p_day_start, p_break_start, p_break_end, p_day_end, note, me)
  on conflict (user_id, effective_from) do update
    set work_days = excluded.work_days, day_start_min = excluded.day_start_min,
        break_start_min = excluded.break_start_min, break_end_min = excluded.break_end_min,
        day_end_min = excluded.day_end_min, note = excluded.note, created_by = me, updated_at = now()
  returning id into new_id;

  perform public._audit(
    case when hist then 'Employee schedule set (historical correction)' else 'Employee schedule set' end,
    format('%s — effective %s; before: %s; after: %s%s',
           target.full_name, p_effective_from, before_txt,
           public._schedule_text(p_work_days, p_day_start, p_break_start, p_break_end, p_day_end),
           case when hist then format('; reason: %s; approved leave keeps its recorded consumption, approved timesheets are not changed', note)
                when note <> '' then format('; note: %s', note) else '' end));
  if p_user <> me then
    perform public._notify(p_user, 'info', format('Your working schedule was updated, effective %s.', p_effective_from), '/timesheet');
  end if;
  return new_id;
end $$;
revoke all on function public.set_employee_schedule(uuid, date, smallint[], integer, integer, integer, integer, text, boolean) from public, anon;
grant execute on function public.set_employee_schedule(uuid, date, smallint[], integer, integer, integer, integer, text, boolean) to authenticated;

-- =====================================================================
-- 3. Company holidays: historical corrections (BUG-002 scope)
-- =====================================================================
-- Past-dated holidays change the working days already used by approved leave
-- and timesheets, so they may only be added or removed through the audited
-- functions below. Future holidays are unchanged (direct writes still work).
-- The guard applies to signed-in app users; a trusted operator in the SQL editor
-- (no auth.uid()) is not blocked, as for the other operator procedures.
-- app.holiday_correction is a transaction-local flag set only by the two
-- functions below; app users cannot set it through the Data API.
create or replace function public.holidays_history_guard()
returns trigger language plpgsql set search_path = '' as $$
declare today date := public.org_today();
begin
  if auth.uid() is null or coalesce(current_setting('app.holiday_correction', true), '') = 'on' then
    return coalesce(new, old);
  end if;
  if (tg_op in ('UPDATE', 'DELETE') and old.holiday_date < today)
     or (tg_op in ('INSERT', 'UPDATE') and new.holiday_date < today) then
    raise exception 'Adding, changing or removing a holiday on a past date is a historical correction. Use Policies & Holidays, tick the historical-correction box and give a reason.';
  end if;
  return coalesce(new, old);
end $$;
drop trigger if exists holidays_history_guard on public.holidays;
create trigger holidays_history_guard before insert or update or delete on public.holidays
  for each row execute function public.holidays_history_guard();

-- SECURITY DEFINER (like set_employee_schedule) so the reason can be written to the
-- audit log; the HR / CHRO check is explicit, the same rule as the holidays policies.
create or replace function public.add_holiday(p_date date, p_name text, p_reason text default '', p_ack_historical boolean default false)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  new_id uuid;
  hist   boolean;
  reason text;
begin
  if auth.uid() is null or not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can manage company holidays.';
  end if;
  if p_date is null then raise exception 'Choose a date.'; end if;
  hist := p_date < public.org_today();
  if hist then
    if not coalesce(p_ack_historical, false) then
      raise exception '% is in the past, so adding it is a historical correction. Tick the historical-correction box and give a reason. Nothing was saved.', p_date;
    end if;
    reason := public._require_correction_reason(p_reason);
  end if;
  perform set_config('app.holiday_correction', 'on', true);
  insert into public.holidays (holiday_date, name) values (p_date, btrim(coalesce(p_name, ''))) returning id into new_id;
  perform set_config('app.holiday_correction', 'off', true);
  if hist then
    perform public._audit('Holiday added (historical correction)',
      format('%s %s — reason: %s; approved leave keeps its recorded consumption, approved timesheets are not changed', btrim(p_name), p_date, reason));
  end if;
  return new_id;
end $$;
revoke all on function public.add_holiday(date, text, text, boolean) from public, anon;
grant execute on function public.add_holiday(date, text, text, boolean) to authenticated;

create or replace function public.remove_holiday(p_id uuid, p_reason text default '', p_ack_historical boolean default false)
returns void language plpgsql security definer set search_path = '' as $$
declare
  h      record;
  hist   boolean;
  reason text;
  n      int;
begin
  if auth.uid() is null or not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can manage company holidays.';
  end if;
  select id, holiday_date, name into h from public.holidays where id = p_id;
  if not found then raise exception 'That holiday was not found. Nothing was changed.'; end if;
  hist := h.holiday_date < public.org_today();
  if hist then
    if not coalesce(p_ack_historical, false) then
      raise exception '% is in the past, so removing it is a historical correction. Tick the historical-correction box and give a reason. Nothing was changed.', h.holiday_date;
    end if;
    reason := public._require_correction_reason(p_reason);
  end if;
  perform set_config('app.holiday_correction', 'on', true);
  delete from public.holidays where id = p_id;
  get diagnostics n = row_count;
  perform set_config('app.holiday_correction', 'off', true);
  if n = 0 then raise exception 'That holiday could not be removed (not allowed). Nothing was changed.'; end if;
  if hist then
    perform public._audit('Holiday removed (historical correction)',
      format('%s %s — reason: %s; approved leave keeps its recorded consumption, approved timesheets are not changed', h.name, h.holiday_date, reason));
  end if;
end $$;
revoke all on function public.remove_holiday(uuid, text, boolean) from public, anon;
grant execute on function public.remove_holiday(uuid, text, boolean) to authenticated;

-- =====================================================================
-- 4. Audit: leave policies show previous -> new values (BUG-003 follow-up)
--    Rebuilt from the 0010 definition; only the leave_policies branch differs.
-- =====================================================================
create or replace function public.audit_row_change() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  d     text;
  who   text;
  oldap text;
  newap text;
begin
  if tg_table_name = 'profiles' then
    if tg_op = 'INSERT' then
      perform public._audit_as_actor('User account created',
        format('%s <%s> — role %s, %s', new.full_name, new.email, public._role_label(new.role), case when new.active then 'active' else 'inactive' end));
      return null;
    end if;
    who := format('%s <%s>', new.full_name, new.email);
    if new.role is distinct from old.role then
      perform public._audit_as_actor(
        case new.role when 'ceo' then 'CEO role assigned'
                      when 'chro' then 'CHRO role assigned'
                      when 'admin' then 'System Administrator role assigned'
                      else 'Role changed' end,
        format('%s: %s -> %s', who, public._role_label(old.role), public._role_label(new.role)));
    end if;
    if new.manager_id is distinct from old.manager_id then
      select full_name into oldap from public.profiles where id = old.manager_id;
      select full_name into newap from public.profiles where id = new.manager_id;
      perform public._audit_as_actor('Reporting approver changed',
        format('%s: %s -> %s', who, coalesce(oldap, 'none'), coalesce(newap, 'none')));
    end if;
    if new.active is distinct from old.active then
      perform public._audit_as_actor(case when new.active then 'Account activated' else 'Account deactivated' end, who);
    end if;
    if new.tracks_time is distinct from old.tracks_time then
      perform public._audit_as_actor('Time tracking changed', format('%s: %s -> %s', who, old.tracks_time, new.tracks_time));
    end if;
    d := concat_ws('; ',
      case when new.full_name is distinct from old.full_name then format('name %s -> %s', old.full_name, new.full_name) end,
      case when new.emp_no is distinct from old.emp_no then format('employee no. %s -> %s', coalesce(old.emp_no, '—'), coalesce(new.emp_no, '—')) end,
      case when new.department is distinct from old.department then format('department %s -> %s', coalesce(old.department, '—'), coalesce(new.department, '—')) end,
      case when new.team is distinct from old.team then format('team %s -> %s', coalesce(old.team, '—'), coalesce(new.team, '—')) end,
      case when new.position is distinct from old.position then format('position %s -> %s', coalesce(old.position, '—'), coalesce(new.position, '—')) end);
    if d <> '' then
      perform public._audit_as_actor('Account details updated', format('%s: %s', who, d));
    end if;
  elsif tg_table_name = 'holidays' then
    d := case when tg_op = 'DELETE' then old.name || ' ' || old.holiday_date else new.name || ' ' || new.holiday_date end;
    perform public._audit('Holiday ' || lower(tg_op), d);
  elsif tg_table_name = 'leave_policies' then
    if (new.days_per_year, new.note) is distinct from (old.days_per_year, old.note) then
      perform public._audit('Leave policy changed', format('%s: %s -> %s days%s', new.type,
        coalesce(old.days_per_year::text, 'unlimited'), coalesce(new.days_per_year::text, 'unlimited'),
        case when new.note is distinct from old.note then ' (note updated)' else '' end));
    end if;
  elsif tg_table_name = 'org_settings' then
    d := concat_ws('; ',
      case when new.org_name is distinct from old.org_name then format('organisation name %s -> %s', old.org_name, new.org_name) end,
      case when new.timezone is distinct from old.timezone then format('time zone %s -> %s', old.timezone, new.timezone) end,
      case when new.hours_per_day is distinct from old.hours_per_day then format('hours per day %s -> %s', old.hours_per_day, new.hours_per_day) end,
      case when new.allowed_email_domain is distinct from old.allowed_email_domain then format('allowed email domain %s -> %s', coalesce(old.allowed_email_domain, 'any'), coalesce(new.allowed_email_domain, 'any')) end,
      case when new.work_days is distinct from old.work_days then format('working days %s -> %s', old.work_days, new.work_days) end,
      case when (new.day_start_min, new.day_end_min) is distinct from (old.day_start_min, old.day_end_min)
           then format('working hours %s-%s -> %s-%s min', old.day_start_min, old.day_end_min, new.day_start_min, new.day_end_min) end,
      case when (new.break_start_min, new.break_end_min) is distinct from (old.break_start_min, old.break_end_min)
           then format('break %s-%s -> %s-%s min', old.break_start_min, old.break_end_min, new.break_start_min, new.break_end_min) end,
      case when new.timesheet_backdate_days is distinct from old.timesheet_backdate_days
           then format('timesheet back-dating %s -> %s day(s)', old.timesheet_backdate_days, new.timesheet_backdate_days) end);
    if d <> '' then
      perform public._audit_as_actor('System settings changed', d);
    end if;
  elsif tg_table_name = 'projects' then
    perform public._audit('Project ' || lower(tg_op), format('%s %s', new.code, new.name));
  end if;
  return null;
end $$;

-- =====================================================================
-- 5. Legacy five-day RPCs no longer used by the application
-- =====================================================================
do $legacy$
declare f text;
begin
  foreach f in array array['public.timesheet_calendar(date,date,uuid)', 'public.team_frozen_days(integer)',
                           'public.reopen_timesheet_day(uuid,date,text)'] loop
    if to_regprocedure(f) is not null then
      execute format('revoke execute on function %s from public, anon, authenticated', f);
      raise notice 'UPDATE 0012: % is no longer callable by app users (unused since update 0009).', f;
    end if;
  end loop;
end $legacy$;

-- =====================================================================
-- 6. Summary
-- =====================================================================
do $sum$
begin
  raise notice 'UPDATE 0012 applied. Historical schedule / holiday corrections now need an acknowledgement and a reason; projects_read: %.',
    (select pg_get_expr(polqual, polrelid) from pg_policy where polrelid = 'public.projects'::regclass and polname = 'projects_read');
end $sum$;

commit;

notify pgrst, 'reload schema';
