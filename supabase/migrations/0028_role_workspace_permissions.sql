-- 0028: task-based role workspaces; restrict identifiable data and report RPCs.
-- Preserves the assigned-approver hierarchy and the HR project/people workflows.
begin;
do $$ begin
  if to_regprocedure('public.project_effort_detail(date,date,uuid)') is null
     or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='project_allocations' and column_name='ended_on') then
    raise exception 'Apply migration 0027 before 0028.';
  end if;
end $$;

drop policy if exists dts_read on public.daily_timesheets;
create policy dts_read on public.daily_timesheets for select to authenticated using ((is_member() AND ((user_id = auth.uid()) OR manages(user_id) OR is_role(VARIADIC ARRAY['hr'::app_role, 'chro'::app_role]))));

drop policy if exists ews_read on public.employee_work_schedules;
create policy ews_read on public.employee_work_schedules for select to authenticated using ((is_member() AND ((user_id = auth.uid()) OR manages(user_id) OR is_role(VARIADIC ARRAY['hr'::app_role, 'chro'::app_role]))));

drop policy if exists lcr_read on public.leave_cancellation_requests;
create policy lcr_read on public.leave_cancellation_requests for select to authenticated using ((is_member() AND ((requested_by = auth.uid()) OR manages(requested_by) OR is_role(VARIADIC ARRAY['hr'::app_role, 'chro'::app_role]))));

drop policy if exists lcons_read on public.leave_consumption;
create policy lcons_read on public.leave_consumption for select to authenticated using ((is_member() AND ((user_id = auth.uid()) OR manages(user_id) OR is_role(VARIADIC ARRAY['hr'::app_role, 'chro'::app_role]))));

drop policy if exists lr_read on public.leave_requests;
create policy lr_read on public.leave_requests for select to authenticated using ((is_member() AND ((user_id = auth.uid()) OR manages(user_id) OR is_role(VARIADIC ARRAY['hr'::app_role, 'chro'::app_role]))));

drop policy if exists ltr_read on public.leave_time_records;
create policy ltr_read on public.leave_time_records for select to authenticated using ((is_member() AND ((user_id = auth.uid()) OR manages(user_id) OR is_role(VARIADIC ARRAY['hr'::app_role, 'chro'::app_role]))));

drop policy if exists project_allocations_read on public.project_allocations;
create policy project_allocations_read on public.project_allocations for select to authenticated using (public.is_member() and ((employee_id = auth.uid()) OR can_manage_project(project_id) OR is_role(VARIADIC ARRAY['hr'::app_role, 'chro'::app_role])));

drop policy if exists pm_read on public.project_members;
create policy pm_read on public.project_members for select to authenticated using ((is_member() AND ((employee_id = auth.uid()) OR is_role(VARIADIC ARRAY['hr'::app_role, 'chro'::app_role]) OR (public.is_role('pm') AND EXISTS ( SELECT 1
   FROM public.projects p
  WHERE p.id = project_members.project_id AND p.pm_id = auth.uid())))));

drop policy if exists te_read on public.time_entries;
create policy te_read on public.time_entries for select to authenticated using ((is_member() AND ((user_id = auth.uid()) OR manages(user_id) OR is_role(VARIADIC ARRAY['hr'::app_role, 'chro'::app_role]) OR (public.is_role('pm') AND EXISTS ( SELECT 1
   FROM public.projects p
  WHERE p.id = time_entries.project_id AND p.pm_id = auth.uid())))));

drop policy if exists tlc_read on public.time_leave_conflicts;
create policy tlc_read on public.time_leave_conflicts for select to authenticated using ((is_member() AND ((user_id = auth.uid()) OR manages(user_id) OR is_role(VARIADIC ARRAY['hr'::app_role, 'chro'::app_role]))));

drop policy if exists tr_read on public.timesheet_reviews;
create policy tr_read on public.timesheet_reviews for select to authenticated using ((is_member() AND ((user_id = auth.uid()) OR manages(user_id) OR is_role(VARIADIC ARRAY['hr'::app_role, 'chro'::app_role]))));

-- The profile row contains more than a name; keep raw records within the actual relationship.
create or replace function public._profile_visible(p_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.profiles me
    where me.id=auth.uid() and me.active and me.role <> 'leadership'
      and (p_id=me.id or p_id=me.manager_id
        or me.role in ('hr','chro','admin')
        or (me.role in ('manager','ceo') and public.manages(p_id))
        or (me.role='pm' and (
          exists(select 1 from public.project_members m join public.projects pr on pr.id=m.project_id
            where pr.pm_id=me.id and p_id in (m.employee_id,m.assigned_by,m.unassigned_by))
          or exists(select 1 from public.time_entries t join public.projects pr on pr.id=t.project_id
            where pr.pm_id=me.id and t.user_id=p_id)
        )))
  );
$$;

create or replace function public._can_view_person(p_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select auth.uid() is null or p_user=auth.uid() or public.manages(p_user) or public.is_role('hr','chro');
$$;

-- Minimal department choices for the authorised assignment picker, not a general profile listing.
create or replace function public.project_candidate_departments(p_project uuid)
returns table(department text) language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_member() or not public.can_manage_project(p_project) then raise exception 'Not allowed.'; end if;
  return query select distinct p.department::text from public.profiles p
    where p.active and p.tracks_time and p.role in ('employee','leader','pm','manager','hr','chro') and p.department is not null
    order by 1;
end $$;
revoke all on function public.project_candidate_departments(uuid) from public, anon;
grant execute on function public.project_candidate_departments(uuid) to authenticated;

CREATE OR REPLACE FUNCTION public.capacity_forecast(p_from date, p_to date, p_scope text, p_project uuid DEFAULT NULL::uuid)
 RETURNS TABLE(user_id uuid, full_name text, department text, role text, week_start date, working_minutes integer, leave_minutes integer, pending_minutes integer, available_minutes integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
    if my_role not in ('manager', 'chro') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'org' then
    if not public.is_role('hr', 'chro') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'project' then
    if p_project is null or not exists (
         select 1 from public.projects pr
         where pr.id = p_project and public.is_role('hr', 'chro')) then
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
end $function$
;

CREATE OR REPLACE FUNCTION public.capacity_plan(p_from date, p_to date, p_scope text, p_project uuid DEFAULT NULL::uuid, p_unit text DEFAULT 'week'::text)
 RETURNS TABLE(user_id uuid, full_name text, department text, role text, emp_no text, bucket_start date, scheduled_minutes integer, leave_minutes integer, pending_minutes integer, available_minutes integer, allocated_minutes integer, working_days integer, leave_days numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
    if my_role not in ('manager', 'chro') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'org' then
    if not public.is_role('hr', 'chro') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'project' then
    if p_project is null or not exists (
         select 1 from public.projects pr
          where pr.id = p_project and public.is_role('hr', 'chro')) then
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
end $function$
;

CREATE OR REPLACE FUNCTION public.capacity_allocation_breakdown(p_from date, p_to date, p_scope text, p_project uuid DEFAULT NULL::uuid)
 RETURNS TABLE(user_id uuid, full_name text, project_id uuid, code text, project_name text, allocated_minutes integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare me uuid := auth.uid(); my_role public.app_role;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then raise exception 'Choose a valid range.'; end if;
  select p.role into my_role from public.profiles p where p.id = me;
  if p_scope = 'team' then
    if my_role not in ('manager', 'chro') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'org' then
    if not public.is_role('hr', 'chro') then raise exception 'Not allowed.'; end if;
  elsif p_scope = 'project' then
    if p_project is null or not exists (
         select 1 from public.projects pr where pr.id = p_project and public.is_role('hr', 'chro')) then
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
end $function$
;

CREATE OR REPLACE FUNCTION public.project_effort_detail(p_from date, p_to date, p_project uuid DEFAULT NULL::uuid)
 RETURNS TABLE(project_id uuid, code text, project_name text, project_status text, pm_name text, start_date date, deadline date, employee_id uuid, employee_name text, department text, team_status text, planned_minutes integer, approved_minutes integer, pending_minutes integer, draft_minutes integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare me uuid := auth.uid(); sees_all boolean := public.is_role('hr','chro');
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
end $function$
;

CREATE OR REPLACE FUNCTION public.project_effort_export(p_from date, p_to date)
 RETURNS TABLE(project_id uuid, code text, project_name text, project_status text, pm_name text, start_date date, deadline date, planned_hours numeric, prior_hours numeric, employee_id uuid, employee_name text, department text, approved_minutes integer, pending_minutes integer, draft_minutes integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  me uuid := auth.uid();
  sees_all boolean := public.is_role('hr', 'chro');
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
end $function$
;

CREATE OR REPLACE FUNCTION public.leave_balance(p_user uuid, p_year integer DEFAULT (EXTRACT(year FROM CURRENT_DATE))::integer)
 RETURNS TABLE(type leave_type, allocated numeric, used numeric, pending numeric, remaining numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not (p_user = auth.uid() or public.manages(p_user) or public.is_role('hr', 'chro')) then
    raise exception 'Not allowed.';
  end if;
  return query select * from public._leave_balance(p_user, p_year);
end $function$
;

CREATE OR REPLACE FUNCTION public.team_availability(p_date date)
 RETURNS TABLE(user_id uuid, working_minutes integer, leave_minutes integer, available_minutes integer, full_leave boolean, am_leave boolean, pm_leave boolean, holiday boolean, non_working boolean, pending_leave boolean, open_conflict boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  me       uuid := auth.uid();
  sees_all boolean := public.is_role('hr', 'chro');
begin
  if me is null or not public.is_member() or public.is_role('ceo','admin') then raise exception 'Not allowed.'; end if;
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
end $function$
;

-- One row per project; no employee identifiers, names, task descriptions or leave data.
create or replace function public.executive_project_effort(p_from date, p_to date, p_project uuid default null)
returns table(project_id uuid, code text, project_name text, project_status text, start_date date, deadline date,
  budget_hours numeric, prior_hours numeric, planned_minutes integer, approved_minutes integer,
  pending_minutes integer, draft_minutes integer)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_member() or not public.is_role('ceo') then raise exception 'Not allowed.'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to-p_from > 400 then raise exception 'Choose a valid date range.'; end if;
  return query
  with projects as (
    select pr.* from public.projects pr where (p_project is null or pr.id=p_project)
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
  ), plan_totals as (
    select a.project_id, sum(a.planned)::int as planned from plans a group by a.project_id
  ), log_totals as (
    select l.project_id, sum(l.approved)::int as approved, sum(l.pending)::int as pending, sum(l.draft)::int as draft
    from logs l group by l.project_id
  )
  select pr.id,pr.code,pr.name,pr.status::text,pr.start_date,pr.deadline,pr.planned_hours::numeric,pr.prior_hours::numeric,
    coalesce(a.planned,0),coalesce(l.approved,0),coalesce(l.pending,0),coalesce(l.draft,0)
    from projects pr left join plan_totals a on a.project_id=pr.id left join log_totals l on l.project_id=pr.id
    order by pr.code,pr.id;
end $$;
revoke all on function public.executive_project_effort(date,date,uuid) from public, anon;
grant execute on function public.executive_project_effort(date,date,uuid) to authenticated;
CREATE OR REPLACE FUNCTION public.can_read_project(p_project uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
      select coalesce(public.is_member() and (
           public.is_role('hr', 'chro')
        or (public.is_role('pm') and exists (select 1 from public.projects p where p.id = p_project and p.pm_id = auth.uid()))
        or exists (select 1 from public.project_members m where m.project_id = p_project and m.employee_id = auth.uid())
        or exists (select 1 from public.time_entries t where t.project_id = p_project and t.user_id = auth.uid())
        or exists (select 1 from public.time_entries t join public.profiles e on e.id = t.user_id
                   where t.project_id = p_project and public.manages(e.id))), false)
    $function$
;
-- Ownership columns left after a role change must not grant a former PM new access.
drop policy if exists projects_read on public.projects;
create policy projects_read on public.projects for select to authenticated
  using (public.is_member() and public.can_read_project(id));
create or replace function public.project_hours()
returns table(project_id uuid, approved_hours numeric, pending_hours numeric)
language sql stable security definer set search_path = '' as $$
  select t.project_id,
     coalesce(sum(extract(epoch from (t.end_time-t.start_time))/3600-t.break_min/60.0) filter(where t.status='approved'),0),
     coalesce(sum(extract(epoch from (t.end_time-t.start_time))/3600-t.break_min/60.0) filter(where t.status='submitted'),0)
  from public.time_entries t
  where public.is_member() and (public.is_role('hr','chro','ceo')
    or (public.is_role('pm') and exists(select 1 from public.projects p where p.id=t.project_id and p.pm_id=auth.uid())))
  group by t.project_id;
$$;

-- Minimal aggregate catalogue, separate from the underlying named owner/description rows.
create or replace function public.executive_project_catalog()
returns table(id uuid, code text, name text, deadline date, planned_hours numeric, prior_hours numeric, status text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_member() or not public.is_role('ceo') then raise exception 'Not allowed.'; end if;
  return query select p.id,p.code,p.name,p.deadline,p.planned_hours::numeric,p.prior_hours::numeric,p.status::text
  from public.projects p order by p.code,p.id;
end $$;
revoke all on function public.executive_project_catalog() from public, anon;
grant execute on function public.executive_project_catalog() to authenticated;

notify pgrst, 'reload schema';
commit;
