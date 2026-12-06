-- =====================================================================
-- ROLLBACK for 0012_qa_remediation_security_stability.sql  (RECOVERY ONLY)
--
-- Use only if update 0012 must be withdrawn and restoring the pre-0012 backup
-- is not possible. Restoring the backup taken before 0012 is the preferred
-- recovery. Deploy the previous (0011) application build at the same time:
-- the 0012 build calls add_holiday / remove_holiday and the 9-argument
-- set_employee_schedule, which this script removes.
--
-- What it does (one transaction): restores the 0011 definitions of
-- set_employee_schedule and audit_row_change, the 0006_five_day definition of
-- can_read_project and its projects_read policy, the legacy RPC grants, and
-- removes the 0012 holiday functions and guard trigger.
-- It changes NO data: schedules, holidays and audit entries written while 0012
-- was live are kept (including reasons stored in schedule notes).
-- WARNING: restoring the 0006_five_day policy brings BUG-001 back on
-- installations that use it (Project Managers cannot create projects).
-- =====================================================================
begin;

do $pre$
begin
  if to_regprocedure('public.remove_holiday(uuid,text,boolean)') is null then
    raise exception '0012 ROLLBACK STOPPED — nothing was changed. 0012 is not applied to this database.';
  end if;
end $pre$;

-- 3. holidays
drop trigger if exists holidays_history_guard on public.holidays;
drop function public.holidays_history_guard();
drop function public.add_holiday(date, text, text, boolean);
drop function public.remove_holiday(uuid, text, boolean);

-- 2. employee schedules: back to the 0011 function
drop function public.set_employee_schedule(uuid, date, smallint[], integer, integer, integer, integer, text, boolean);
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
grant execute on function public.set_employee_schedule(uuid, date, smallint[], integer, integer, integer, integer, text) to authenticated;
drop function public._schedule_text(smallint[], int, int, int, int);
drop function public._require_correction_reason(text);

-- 4. audit trigger function: back to the 0010 definition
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
    perform public._audit('Leave policy changed', format('%s = %s days', new.type, coalesce(new.days_per_year::text, 'unlimited')));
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

-- 1. projects (only installations that have the 0006_five_day visibility function)
do $proj$
begin
  if to_regprocedure('public.can_read_project(uuid)') is null then return; end if;
  execute $f$create or replace function public.can_read_project(p_project uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(public.is_member() and (
       public.is_role('hr', 'leadership', 'admin')
    or exists (select 1 from public.projects p where p.id = p_project and p.pm_id = auth.uid())
    or exists (select 1 from public.project_members m where m.project_id = p_project and m.employee_id = auth.uid())
    or exists (select 1 from public.time_entries t where t.project_id = p_project and t.user_id = auth.uid())
    or exists (select 1 from public.time_entries t join public.profiles e on e.id = t.user_id
               where t.project_id = p_project and e.manager_id = auth.uid())), false)
$$;$f$;
  if exists (select 1 from pg_policy where polrelid = 'public.projects'::regclass and polname = 'projects_read'
             and pg_get_expr(polqual, polrelid) ~ 'can_read_project') then
    drop policy projects_read on public.projects;
    create policy projects_read on public.projects for select to authenticated using (public.can_read_project(id));
  end if;
end $proj$;

-- 5. legacy five-day RPC grants as 0006_five_day left them
do $legacy$
declare f text;
begin
  foreach f in array array['public.timesheet_calendar(date,date,uuid)', 'public.team_frozen_days(integer)',
                           'public.reopen_timesheet_day(uuid,date,text)'] loop
    if to_regprocedure(f) is not null then
      execute format('grant execute on function %s to authenticated', f);
    end if;
  end loop;
end $legacy$;

commit;
notify pgrst, 'reload schema';
