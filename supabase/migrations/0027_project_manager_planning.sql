-- 0027: Project manager planning, assignment and reporting consistency.
-- Apply after 0026. End plans prospectively; retain the original rows and past timesheets.
begin;
do $pre$
begin
  if to_regclass('public.project_allocations') is null
     or to_regprocedure('public.accept_timesheet_suggestion(uuid,uuid,text,text,time without time zone,time without time zone,integer,text)') is null
     or to_regprocedure('public.project_effort_export(date,date)') is null then
    raise exception 'Apply updates through 0026 before the 0027 project manager migration.';
  end if;
end $pre$;
alter table public.project_allocations add column if not exists ended_on date;

-- Ended_on is the FIRST date no longer planned. Do not reactivate old plans accidentally.
update public.project_allocations a set ended_on = public.org_today()
where a.ended_on is null and a.to_date >= public.org_today()
and not exists (
  select 1 from public.projects p join public.profiles e on e.id = a.employee_id
  where p.id = a.project_id and p.status = 'active' and e.active and e.tracks_time
    and public._has_personal_workflow(e.id)
    and (p.pm_id = e.id or exists (select 1 from public.project_members m
      where m.project_id = p.id and m.employee_id = e.id and m.active))
);

-- A project row lock serialises new plans, unassigning, and archiving.
create or replace function public.set_project_allocation(
  p_project uuid, p_employee uuid, p_from date, p_to date, p_hours numeric,
  p_note text default '', p_id uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); rid uuid; clash record; pr public.projects; emp public.profiles;
begin
  if uid is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not public.can_manage_project(p_project) then
    raise exception 'You can only plan work on projects you manage.';
  end if;
  select * into pr from public.projects where id = p_project for update;
  if not found or pr.status <> 'active' then raise exception 'Reactivate the project before planning work.'; end if;
  -- Lock the person as well, so a concurrent deactivation cannot leave newly booked hours behind.
  select * into emp from public.profiles where id = p_employee for share;
  if not found or not emp.active or not emp.tracks_time or not public._has_personal_workflow(p_employee) then
    raise exception 'ALLOCATION_NOT_EMPLOYEE: That person does not keep a timesheet.';
  end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'The last day must not be before the first day.'; end if;
  if p_to - p_from > 730 then raise exception 'Plan at most two years at a time.'; end if;
  if p_hours is null or p_hours < 0.5 or p_hours > 80 or mod(p_hours, 0.5) <> 0 then raise exception 'Planned hours per week must be between 0.5 and 80.'; end if;
  if (pr.start_date is not null and p_from < pr.start_date) or (pr.deadline is not null and p_to > pr.deadline) then
    raise exception 'Plan dates must be within the project start date and deadline.';
  end if;
  if p_employee is distinct from pr.pm_id and not exists (select 1 from public.project_members m
                  where m.project_id = p_project and m.employee_id = p_employee and m.active) then
    raise exception 'ALLOCATION_NOT_MEMBER: Add the person to the project team first.';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('stl:alloc:' || p_project::text || p_employee::text, 0));
  select a.from_date, a.to_date into clash from public.project_allocations a
   where a.project_id = p_project and a.employee_id = p_employee
     and (p_id is null or a.id <> p_id)
     and a.from_date <= p_to and a.to_date >= p_from
     and (a.ended_on is null or (a.ended_on > p_from and a.ended_on > a.from_date))
   limit 1;
  if found then
    raise exception 'ALLOCATION_OVERLAP: This person already has planned work on this project from % to %. Change that period instead.', clash.from_date, clash.to_date;
  end if;

  if p_id is null then
    insert into public.project_allocations(project_id, employee_id, from_date, to_date, hours_per_week, note, created_by)
    values (p_project, p_employee, p_from, p_to, p_hours, left(coalesce(p_note, ''), 200), uid)
    returning id into rid;
  else
    update public.project_allocations
       set from_date = p_from, to_date = p_to, hours_per_week = p_hours, note = left(coalesce(p_note, ''), 200)
     where id = p_id and project_id = p_project and employee_id = p_employee and ended_on is null
    returning id into rid;
    if rid is null then raise exception 'That planned work no longer exists.'; end if;
  end if;

  insert into public.audit_logs(actor_id, actor_name, action, detail)
  values (uid, (select full_name from public.profiles where id = uid),
          case when p_id is null then 'Project work planned' else 'Project plan changed' end,
          format('%s h/week for %s on %s, %s to %s',
                 p_hours, (select full_name from public.profiles where id = p_employee),
                 (select code from public.projects where id = p_project), p_from, p_to));
  return rid;
end $$;
create or replace function public.assign_project_member(p_project uuid, p_employee uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  pr    public.projects;
  emp   public.profiles;
  new_id uuid;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not public.can_manage_project(p_project) then
    raise exception 'You can only change the team of projects you manage.';
  end if;
  select * into pr from public.projects where id = p_project for update;
  if not found then raise exception 'Project not found.'; end if;
  if pr.status <> 'active' then
    raise exception 'Project % is archived. Reactivate it before assigning people.', pr.code;
  end if;
  select * into emp from public.profiles where id = p_employee for share;
  if not found then raise exception 'Employee not found.'; end if;
  if not emp.active then raise exception '% is inactive and cannot be assigned to a project.', emp.full_name; end if;
  if not emp.tracks_time or not public._has_personal_workflow(emp.id) then
    raise exception 'Only active people who track time can be assigned.';
  end if;
  if emp.id = pr.pm_id then raise exception 'The project manager already has access to this project.'; end if;
  if exists (select 1 from public.project_members
             where project_id = p_project and employee_id = p_employee and active) then
    raise exception '% is already assigned to %.', emp.full_name, pr.code;
  end if;

  begin
    insert into public.project_members(project_id, employee_id, assigned_by)
    values (p_project, p_employee, me) returning id into new_id;
  exception when unique_violation then
    raise exception '% is already assigned to %.', emp.full_name, pr.code;
  end;

  if p_employee <> me then
    perform public._notify(p_employee, 'info',
      format('%s added you to project %s — %s. You can now log time on it.',
             (select full_name from public.profiles where id = me), pr.code, pr.name), '/timesheet');
  end if;
  perform public._audit('Project member assigned', format('%s → %s %s', emp.full_name, pr.code, pr.name));
  return new_id;
end $$;
create or replace function public.unassign_project_member(p_project uuid, p_employee uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me  uuid := auth.uid();
  pr  public.projects;
  m   public.project_members;
  who text;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not public.can_manage_project(p_project) then
    raise exception 'You can only change the team of projects you manage.';
  end if;
  select * into pr from public.projects where id = p_project for update;
  if not found then raise exception 'Project not found.'; end if;
  select * into m from public.project_members
   where project_id = p_project and employee_id = p_employee and active for update;
  if not found then raise exception 'This person is not currently assigned to %.', pr.code; end if;

  update public.project_members
     set active = false, unassigned_at = now(), unassigned_by = me, updated_at = now()
   where id = m.id;

  select full_name into who from public.profiles where id = p_employee;
  if p_employee <> me then
    perform public._notify(p_employee, 'info',
      format('%s removed you from project %s — %s. Your past time entries are unchanged.',
             (select full_name from public.profiles where id = me), pr.code, pr.name), '/timesheet');
  end if;
  perform public._audit('Project member unassigned', format('%s ← %s %s', who, pr.code, pr.name));
end $$;

-- End only today's and future planned minutes. Old rows remain available for history.
create or replace function public._end_project_plans() returns trigger
language plpgsql security definer set search_path = '' as $$
declare d date := public.org_today();
begin
  if tg_table_name = 'projects' then
    if old.status = 'active' and new.status = 'archived' then
      update public.project_allocations set ended_on = d
        where project_id = new.id and to_date >= d and ended_on is null;
    end if;
  elsif tg_table_name = 'project_members' then
    if old.active and not new.active then
      update public.project_allocations a set ended_on = d
        where a.project_id = new.project_id and a.employee_id = new.employee_id
          and a.to_date >= d and a.ended_on is null
          and not exists (select 1 from public.projects p where p.id = a.project_id and p.pm_id = a.employee_id);
    end if;
  elsif tg_table_name = 'profiles' then
    if (not new.active or not new.tracks_time or not public._has_personal_workflow(new.id))
       and (old.active and old.tracks_time) then
      update public.project_allocations set ended_on = d
        where employee_id = new.id and to_date >= d and ended_on is null;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists project_archive_end_plans on public.projects;
create trigger project_archive_end_plans after update of status on public.projects
for each row execute function public._end_project_plans();
drop trigger if exists member_end_plans on public.project_members;
create trigger member_end_plans after update of active on public.project_members
for each row execute function public._end_project_plans();
drop trigger if exists profile_end_plans on public.profiles;
create trigger profile_end_plans after update of active, tracks_time, role on public.profiles
for each row execute function public._end_project_plans();

-- Prevent date edits leaving live plans outside the project range.
create or replace function public._project_dates_match_plans() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if (new.start_date, new.deadline) is distinct from (old.start_date, old.deadline)
     and exists (select 1 from public.project_allocations a where a.project_id = old.id
       and a.ended_on is null and a.to_date >= public.org_today()
       and ((new.start_date is not null and a.from_date < new.start_date)
         or (new.deadline is not null and a.to_date > new.deadline))) then
    raise exception 'Adjust the affected planned work before changing the project dates.';
  end if;
  return new;
end $$;
drop trigger if exists project_dates_match_plans on public.projects;
create trigger project_dates_match_plans before update of start_date, deadline on public.projects
for each row execute function public._project_dates_match_plans();

-- Use one per-project daily calculation for all reports, including rounding.
-- Cumulative rounding makes a complete seven/three-day week add up to the weekly rate.
create or replace function public._allocated_minutes_by_project(p_user uuid, p_date date)
returns table (project_id uuid, minutes integer)
language plpgsql stable security definer set search_path = '' as $$
declare s public.work_schedule; wd int; day_number int;
begin
  if public.employee_working_minutes(p_user, p_date) <= 0 then return; end if;
  s := public.get_employee_work_schedule(p_user, p_date);
  wd := coalesce(array_length(s.work_days, 1), 0);
  if wd = 0 then return; end if;
  select count(*)::int into day_number from unnest(s.work_days) d where d <= extract(isodow from p_date);
  return query
    select a.project_id,
       sum(round(a.hours_per_week * 60 * day_number / wd)
         - round(a.hours_per_week * 60 * (day_number-1) / wd))::int
    from public.project_allocations a
    where a.employee_id = p_user and p_date between a.from_date and a.to_date
      and (a.ended_on is null or p_date < a.ended_on)
    group by a.project_id;
end $$;
create or replace function public._allocated_minutes(p_user uuid, p_date date)
returns integer language sql stable security definer set search_path = '' as $$
  select coalesce(sum(b.minutes), 0)::int from public._allocated_minutes_by_project(p_user,p_date) b;
$$;

-- Search eligible candidates in the database BEFORE the result limit; no missing names
-- when the first page of the directory has already been assigned.
create or replace function public.project_assignment_candidates(
  p_project uuid, p_query text default '', p_department text default '', p_role text default '')
returns table(id uuid, full_name text, email text, department text, role public.app_role, "position" text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.can_manage_project(p_project) then raise exception 'Not allowed.'; end if;
  return query
    select e.id, e.full_name, e.email, e.department, e.role, e.position
    from public.profiles e join public.projects p on p.id = p_project
    where p.status = 'active' and e.active and e.tracks_time and public._has_personal_workflow(e.id)
      and e.id is distinct from p.pm_id
      and not exists (select 1 from public.project_members m where m.project_id = p.id and m.employee_id = e.id and m.active)
      and (coalesce(p_query,'') = '' or strpos(lower(e.full_name),lower(p_query)) > 0 or strpos(lower(e.email),lower(p_query)) > 0)
      and (coalesce(p_department,'') = '' or e.department = p_department)
      and (coalesce(p_role,'') = '' or e.role::text = p_role)
    order by e.full_name, e.id limit 26;
end $$;

-- Per-person planned vs logged effort in the SELECTED date range. No repeat of the
-- lifetime project budget in each row; current team members appear even with zero entries.
create or replace function public.project_effort_detail(p_from date, p_to date, p_project uuid default null)
returns table(project_id uuid, code text, project_name text, project_status text, pm_name text,
  start_date date, deadline date, employee_id uuid, employee_name text, department text,
  team_status text, planned_minutes integer, approved_minutes integer, pending_minutes integer, draft_minutes integer)
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := auth.uid(); sees_all boolean := public.is_role('hr','chro','ceo');
begin
  if me is null or not public.is_member() or not (sees_all or public.is_role('pm')) then raise exception 'Not allowed.'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then raise exception 'Choose a valid range of at most 401 days.'; end if;
  if p_project is not null and not exists(select 1 from public.projects pr where pr.id=p_project and (sees_all or pr.pm_id=me)) then raise exception 'Not allowed.'; end if;
  return query
  with projects as (
    select pr.* from public.projects pr where (sees_all or pr.pm_id=me) and (p_project is null or pr.id=p_project)
  ), people as (
    select m.project_id, m.employee_id from public.project_members m join projects pr on pr.id=m.project_id
    where m.active or ((m.assigned_at at time zone (select timezone from public.org_settings))::date <= p_to
      and coalesce((m.unassigned_at at time zone (select timezone from public.org_settings))::date, p_to) >= p_from)
    union select pr.id, pr.pm_id from projects pr join public.profiles e on e.id=pr.pm_id where e.tracks_time
    union select t.project_id, t.user_id from public.time_entries t join projects pr on pr.id=t.project_id where t.work_date between p_from and p_to
    union select a.project_id, a.employee_id from public.project_allocations a join projects pr on pr.id=a.project_id
      where a.from_date <= p_to and a.to_date >= p_from and (a.ended_on is null or a.ended_on > greatest(a.from_date,p_from))
  ), logs as (
    select t.project_id,t.user_id,
      coalesce(sum(extract(epoch from (t.end_time-t.start_time))/60-t.break_min) filter (where t.status='approved'),0)::int as approved,
      coalesce(sum(extract(epoch from (t.end_time-t.start_time))/60-t.break_min) filter (where t.status='submitted'),0)::int as pending,
      coalesce(sum(extract(epoch from (t.end_time-t.start_time))/60-t.break_min) filter (where t.status in ('draft','changes')),0)::int as draft
    from public.time_entries t join projects pr on pr.id=t.project_id
    where t.work_date between p_from and p_to group by t.project_id,t.user_id
  ), plans as (
    select pe.project_id,pe.employee_id,coalesce(sum(b.minutes),0)::int as planned
    from people pe join public.project_allocations pa on pa.project_id=pe.project_id and pa.employee_id=pe.employee_id
    cross join lateral generate_series(greatest(p_from,pa.from_date),least(p_to,pa.to_date,coalesce(pa.ended_on-1,pa.to_date)),interval '1 day') g
    cross join lateral public._allocated_minutes_by_project(pe.employee_id,g::date) b
    where b.project_id=pe.project_id group by pe.project_id,pe.employee_id
  )
  select pr.id,pr.code,pr.name,pr.status::text,coalesce(pm.full_name,'Not assigned'),
    pr.start_date,pr.deadline,e.id,coalesce(e.full_name,'No team or time'),e.department,
    case when e.id is null then 'No team or time'
         when not e.active or not e.tracks_time then 'Unavailable'
         when e.id=pr.pm_id then 'Project manager'
         when exists(select 1 from public.project_members m where m.project_id=pr.id and m.employee_id=e.id and m.active) then 'Assigned'
         else 'Former / historical' end,
    coalesce(a.planned,0),coalesce(l.approved,0),coalesce(l.pending,0),coalesce(l.draft,0)
  from projects pr left join public.profiles pm on pm.id=pr.pm_id
  left join people pe on pe.project_id=pr.id left join public.profiles e on e.id=pe.employee_id
  left join logs l on l.project_id=pr.id and l.user_id=e.id
  left join plans a on a.project_id=pr.id and a.employee_id=e.id
  order by pr.code,e.full_name,e.id;
end $$;

-- The employee sees their own project plans, not anyone else's.
create or replace function public.my_project_plan(p_from date, p_to date)
returns table(project_id uuid, code text, project_name text, planned_minutes integer)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_member() or not exists(select 1 from public.profiles e where e.id=auth.uid() and e.tracks_time) then raise exception 'Not allowed.'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to-p_from > 31 then raise exception 'Choose at most 32 days.'; end if;
  return query
    select p.id,p.code,p.name,coalesce(sum(b.minutes),0)::int
    from public.projects p
    left join lateral (select a.minutes from generate_series(p_from,p_to,interval '1 day') g
      cross join lateral public._allocated_minutes_by_project(auth.uid(),g::date) a where a.project_id=p.id) b on true
    where p.status='active' and public._can_log_to_project(auth.uid(),p.id)
    group by p.id,p.code,p.name order by p.code;
end $$;
create or replace function public.capacity_allocation_breakdown(
  p_from date, p_to date, p_scope text, p_project uuid default null)
returns table (user_id uuid, full_name text, project_id uuid, code text, project_name text, allocated_minutes integer)
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := auth.uid(); my_role public.app_role;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then raise exception 'Choose a valid range.'; end if;
  select p.role into my_role from public.profiles p where p.id = me;
  if p_scope = 'team' then
    if my_role not in ('manager', 'chro', 'ceo') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'org' then
    if not public.is_role('hr', 'chro', 'ceo') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'project' then
    if p_project is null or not exists (
         select 1 from public.projects pr where pr.id = p_project and ((my_role = 'pm' and pr.pm_id = me) or public.is_role('hr', 'chro', 'ceo'))) then
      raise exception 'Not allowed.';
    end if;
  else
    raise exception 'Unknown scope.';
  end if;

  return query
  with people as (
    select p.id, p.full_name from public.profiles p
     where p.active and public._has_personal_workflow(p.id) and (p_scope <> 'project' or p.tracks_time)
       and case p_scope
             when 'team' then public._assigned_approver(p.id) = me
             when 'org'  then true
             else p.id in (select m.employee_id from public.project_members m where m.project_id = p_project and m.active
                           union select pr.pm_id from public.projects pr where pr.id = p_project)
           end
  ),
  spread as (
    select pe.id, pe.full_name, b.project_id, b.minutes
      from people pe
      cross join generate_series(p_from, p_to, interval '1 day') g
      cross join lateral public._allocated_minutes_by_project(pe.id, g::date) b
  )
  select s.id, s.full_name,
         case when my_role='pm' and pr.pm_id is distinct from me then null::uuid else s.project_id end,
         case when my_role='pm' and pr.pm_id is distinct from me then 'OTHER' else pr.code end,
         case when my_role='pm' and pr.pm_id is distinct from me then 'Other project commitments' else pr.name end,
         sum(s.minutes)::int
    from spread s join public.projects pr on pr.id = s.project_id
   group by 1,2,3,4,5
   having sum(s.minutes) > 0
   order by 2,4,1,3;
end $$;
create or replace function public.set_jira_project_mapping(p_project uuid, p_site text, p_key text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  uid uuid := auth.uid();
  k text := upper(btrim(coalesce(p_key, '')));
  sname text;
  mid uuid;
  other text;
begin
  if uid is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not public.can_manage_project(p_project) then raise exception 'You can only manage Jira mappings for projects you manage.'; end if;
  if not exists (select 1 from public.projects where id=p_project and status='active') then
    raise exception 'Reactivate the project before adding a Jira mapping.';
  end if;
  if k !~ '^[A-Z][A-Z0-9_]{1,19}$' then raise exception 'Enter the Jira project KEY (letters and digits, for example PAY).'; end if;
  select s.site_name into sname from public.jira_sites_for_mapping() s where s.site_id = p_site;
  if not found then raise exception 'Choose one of your Jira sites. Connect Jira in My Profile first if none is listed.'; end if;

  insert into public.jira_project_mappings(site_id, site_name, jira_project_key, project_id, created_by)
  values (p_site, sname, k, p_project, uid)
  on conflict (site_id, jira_project_key) do nothing
  returning id into mid;
  if mid is null then
    select p.code into other from public.jira_project_mappings m join public.projects p on p.id = m.project_id
     where m.site_id = p_site and m.jira_project_key = k;
    if exists (select 1 from public.jira_project_mappings m where m.site_id = p_site and m.jira_project_key = k and m.project_id = p_project) then
      raise exception 'JIRA_MAPPING_EXISTS: % on this Jira site is already mapped to this project.', k;
    end if;
    raise exception 'JIRA_MAPPING_CONFLICT: % on this Jira site is already mapped to project %. Remove that mapping first.', k, coalesce(other, 'another project');
  end if;
  insert into public.audit_logs(actor_id, actor_name, action, detail)
  values (uid, (select full_name from public.profiles where id = uid), 'Jira project mapped',
          format('Jira project %s (%s) mapped to project %s', k, sname, (select code from public.projects where id = p_project)));
  return mid;
end $$;

revoke all on function public._end_project_plans(), public._project_dates_match_plans(),
 public._allocated_minutes(uuid,date), public._allocated_minutes_by_project(uuid,date) from public, anon, authenticated;
revoke all on function public.project_assignment_candidates(uuid,text,text,text),
 public.project_effort_detail(date,date,uuid), public.my_project_plan(date,date) from public, anon;
grant execute on function public.project_assignment_candidates(uuid,text,text,text),
 public.project_effort_detail(date,date,uuid), public.my_project_plan(date,date) to authenticated;
create or replace function public.capacity_plan(
  p_from date, p_to date, p_scope text, p_project uuid default null, p_unit text default 'week')
returns table (
  user_id uuid, full_name text, department text, role text, emp_no text,
  bucket_start date, scheduled_minutes integer, leave_minutes integer, pending_minutes integer,
  available_minutes integer, allocated_minutes integer, working_days integer, leave_days numeric)
language plpgsql stable security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  my_role public.app_role;
  unit text := case when p_unit = 'month' then 'month' else 'week' end;
  max_days int := case when p_unit = 'month' then 400 else 120 end;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a valid range.'; end if;
  if p_to - p_from > max_days then
    raise exception 'Choose a shorter range (at most 17 weeks, or 13 months).';
  end if;
  select p.role into my_role from public.profiles p where p.id = me;

  -- the same scope rules as capacity_forecast (update 0015), so nobody sees more than before
  if p_scope = 'team' then
    if my_role not in ('manager', 'chro', 'ceo') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'org' then
    if not public.is_role('hr', 'chro', 'ceo') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'project' then
    if p_project is null or not exists (
         select 1 from public.projects pr
          where pr.id = p_project and ((my_role = 'pm' and pr.pm_id = me) or public.is_role('hr', 'chro', 'ceo'))) then
      raise exception 'Not allowed.';
    end if;
  else
    raise exception 'Unknown scope.';
  end if;

  return query
  with people as (
    select p.id, p.full_name, coalesce(nullif(btrim(p.department), ''), 'Unassigned') as dept,
           p.role::text as r, coalesce(p.emp_no, '') as emp
      from public.profiles p
     where p.active and public._has_personal_workflow(p.id) and (p_scope <> 'project' or p.tracks_time)
       and case p_scope
             when 'team' then public._assigned_approver(p.id) = me
             when 'org'  then true
             else p.id in (select m.employee_id from public.project_members m
                            where m.project_id = p_project and m.active
                           union
                           select pr.pm_id from public.projects pr where pr.id = p_project)
           end
  ),
  days as (
    select pe.id, pe.full_name, pe.dept, pe.r, pe.emp, g::date as d,
           public.employee_working_minutes(pe.id, g::date) as wm,
           public.employee_leave_minutes(pe.id, g::date)   as lm,
           public._allocated_minutes(pe.id, g::date)       as am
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
  select w.id, w.full_name, w.dept, w.r, w.emp,
         date_trunc(unit, w.d)::date,
         sum(w.wm)::int,
         sum(least(w.lm, w.wm))::int,
         sum(least(w.pm, greatest(0, w.wm - w.lm)))::int,
         sum(greatest(0, w.wm - w.lm))::int,
         sum(w.am)::int,
         count(*) filter (where w.wm > 0)::int,
         coalesce(sum(case when w.wm > 0 and w.lm >= w.wm then 1
                           when w.wm > 0 and w.lm > 0 then 0.5 else 0 end), 0)::numeric
    from withpend w
   group by w.id, w.full_name, w.dept, w.r, w.emp, date_trunc(unit, w.d)
   order by 6, 2, 1;
end $$;
create or replace function public.capacity_forecast(p_from date, p_to date, p_scope text, p_project uuid default null)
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
         where pr.id = p_project and ((my_role = 'pm' and pr.pm_id = me) or public.is_role('hr', 'chro', 'ceo'))) then
      raise exception 'Not allowed.';
    end if;
  else
    raise exception 'Unknown scope.';
  end if;

  return query
  with people as (
    select p.id, p.full_name, coalesce(nullif(btrim(p.department), ''), 'Unassigned') as dept, p.role::text as r
    from public.profiles p
    where p.active and public._has_personal_workflow(p.id) and (p_scope <> 'project' or p.tracks_time)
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
  order by 5, 2, 1;
end $$;
create or replace function public.remove_project_allocation(p_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); a public.project_allocations;
begin
  if uid is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  select * into a from public.project_allocations where id = p_id for update;
  if not found then return false; end if;
  if not public.can_manage_project(a.project_id) then raise exception 'You can only plan work on projects you manage.'; end if;
  if a.ended_on is not null or a.to_date < public.org_today() then return false; end if;
  update public.project_allocations set ended_on = public.org_today() where id = p_id;
  insert into public.audit_logs(actor_id, actor_name, action, detail)
  values (uid, (select full_name from public.profiles where id = uid), 'Project plan ended',
          format('%s h/week for %s on %s, %s to %s', a.hours_per_week,
                 (select full_name from public.profiles where id = a.employee_id),
                 (select code from public.projects where id = a.project_id), a.from_date, a.to_date));
  return true;
end $$;
create or replace function public.project_team_counts()
returns table(project_id uuid, eligible_assigned integer, unavailable_assigned integer)
language sql stable security definer set search_path = '' as $$
  select pr.id,
    count(m.id) filter(where e.active and e.tracks_time and public._has_personal_workflow(e.id) and e.id is distinct from pr.pm_id)::int,
    count(m.id) filter(where not(e.active and e.tracks_time and public._has_personal_workflow(e.id)))::int
  from public.projects pr
  left join public.project_members m on m.project_id=pr.id and m.active
  left join public.profiles e on e.id=m.employee_id
  where public.is_member() and (public.is_role('hr','chro','ceo') or (public.is_role('pm') and pr.pm_id=auth.uid()))
  group by pr.id order by pr.id
$$;
revoke all on function public.project_team_counts() from public,anon;
grant execute on function public.project_team_counts() to authenticated;
commit;
