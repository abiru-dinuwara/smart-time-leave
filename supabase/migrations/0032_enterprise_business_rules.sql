-- Derive future plans again when their workforce inputs change. Apply after 0031.
-- The queue is deliberately separate from the approval transaction's external side effects.
begin;
do $$ begin
  if to_regprocedure('public._rebalance_project_plan(uuid)') is null then
    raise exception 'Apply updates through 0031 first.';
  end if;
end $$;

create table if not exists public.project_replan_queue (
  -- Derived row: intentionally no FK row lock on other projects during planner transactions.
  -- A removed/archived project is harmless; the worker discards the job.
  project_id uuid primary key,
  revision bigint not null default 1,
  queued_at timestamptz not null default clock_timestamp()
);
create index if not exists project_replan_queue_order_idx on public.project_replan_queue(queued_at,project_id);
alter table public.project_replan_queue enable row level security;
revoke all on public.project_replan_queue from public, anon, authenticated, service_role;
-- Do not expose queue or workforce data. Only a project-scoped pending flag and a
-- one-job service RPC are callable from outside the database.

create or replace function public._queue_project_replan(p_project uuid)
returns void language sql security definer set search_path='' as $$
  insert into public.project_replan_queue(project_id)
  select p.id from public.projects p where p.id=p_project and p.status='active'
  on conflict(project_id) do update set revision=public.project_replan_queue.revision+1,
    queued_at=clock_timestamp();
$$;
revoke all on function public._queue_project_replan(uuid) from public,anon,authenticated,service_role;

create or replace function public._queue_workforce_replan(p_employee uuid default null,p_except uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare pr uuid;
begin
  for pr in select p.id from public.projects p where p.status='active'
    and (p_except is null or p.id<>p_except)
    and (p_employee is null or exists(select 1 from public.project_members m where m.project_id=p.id and m.employee_id=p_employee and m.active)
      or exists(select 1 from public.project_plan_preferences f where f.project_id=p.id and f.employee_id=p_employee))
    order by p.id
  loop perform public._queue_project_replan(pr); end loop;
end $$;
revoke all on function public._queue_workforce_replan(uuid,uuid) from public,anon,authenticated,service_role;

create or replace function public._queue_workforce_change() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if tg_table_name='leave_time_records' then
    if tg_op<>'INSERT' then
      if old.work_date>=public.org_today() and old.status='active' then
        perform public._queue_workforce_replan(old.user_id);
      end if;
    end if;
    if tg_op<>'DELETE' then
      if new.work_date>=public.org_today() and new.status='active' then
        perform public._queue_workforce_replan(new.user_id);
      end if;
    end if;
  elsif tg_table_name='leave_requests' then
    if tg_op='UPDATE' then
      if (old.status,old.start_date,old.end_date,old.half) is not distinct from (new.status,new.start_date,new.end_date,new.half) then return new; end if;
    end if;
    if tg_op<>'INSERT' then
      if old.status='approved' and old.end_date>=public.org_today() then perform public._queue_workforce_replan(old.user_id); end if;
    end if;
    if tg_op<>'DELETE' then
      if new.status='approved' and new.end_date>=public.org_today() then perform public._queue_workforce_replan(new.user_id); end if;
    end if;
  elsif tg_table_name='employee_work_schedules' then
    if tg_op<>'INSERT' then perform public._queue_workforce_replan(old.user_id); end if;
    if tg_op<>'DELETE' then perform public._queue_workforce_replan(new.user_id); end if;
  elsif tg_table_name='holidays' then
    if tg_op='DELETE' then
      if old.holiday_date>=public.org_today() then perform public._queue_workforce_replan(); end if;
    elsif tg_op='INSERT' then
      if new.holiday_date>=public.org_today() then perform public._queue_workforce_replan(); end if;
    elsif greatest(old.holiday_date,new.holiday_date)>=public.org_today() then
      perform public._queue_workforce_replan();
    end if;
  elsif tg_table_name='org_settings' then
    if (old.work_days,old.day_start_min,old.break_start_min,old.break_end_min,old.day_end_min,old.timezone)
       is distinct from (new.work_days,new.day_start_min,new.break_start_min,new.break_end_min,new.day_end_min,new.timezone) then
      perform public._queue_workforce_replan();
    end if;
  elsif tg_table_name='profiles' then
    if (old.active,old.tracks_time,old.role) is distinct from (new.active,new.tracks_time,new.role) then
      perform public._queue_workforce_replan(new.id);
    end if;
  elsif tg_table_name='time_entries' then
    -- Approved actuals change budget consumption; drafts and submissions never do.
    if tg_op='UPDATE' then
      if (old.status,old.project_id,old.start_time,old.end_time,old.break_min)
        is not distinct from (new.status,new.project_id,new.start_time,new.end_time,new.break_min) then return new; end if;
    end if;
    if tg_op<>'INSERT' then
      if old.status='approved' then
        perform public._queue_project_replan(old.project_id);
        perform public._queue_workforce_replan(old.user_id,old.project_id);
      end if;
    end if;
    if tg_op<>'DELETE' then
      if new.status='approved' then
        perform public._queue_project_replan(new.project_id);
        perform public._queue_workforce_replan(new.user_id,new.project_id);
      end if;
    end if;
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end $$;
revoke all on function public._queue_workforce_change() from public,anon,authenticated,service_role;

drop trigger if exists stla_replan_leave on public.leave_time_records;
create trigger stla_replan_leave after insert or update of status,leave_minutes,work_date,user_id or delete
on public.leave_time_records for each row execute function public._queue_workforce_change();
drop trigger if exists stla_replan_leave_request on public.leave_requests;
create trigger stla_replan_leave_request after insert or update of status,start_date,end_date,half or delete
on public.leave_requests for each row execute function public._queue_workforce_change();
drop trigger if exists stla_replan_schedule on public.employee_work_schedules;
create trigger stla_replan_schedule after insert or update or delete
on public.employee_work_schedules for each row execute function public._queue_workforce_change();
drop trigger if exists stla_replan_holiday on public.holidays;
create trigger stla_replan_holiday after insert or update of holiday_date or delete
on public.holidays for each row execute function public._queue_workforce_change();
drop trigger if exists stla_replan_org on public.org_settings;
create trigger stla_replan_org after update on public.org_settings for each row execute function public._queue_workforce_change();
drop trigger if exists stla_replan_profile on public.profiles;
create trigger stla_replan_profile after update of active,tracks_time,role on public.profiles
for each row execute function public._queue_workforce_change();
drop trigger if exists stla_replan_actual on public.time_entries;
create trigger stla_replan_actual after insert or update of status,project_id,start_time,end_time,break_min or delete
on public.time_entries for each row execute function public._queue_workforce_change();

-- Project assignment and budget edits already replan their own project in 0031.
-- Queue the other projects of the affected people to reconsider newly freed capacity.
create or replace function public._queue_related_project_changes() returns trigger
language plpgsql security definer set search_path='' as $$
declare person uuid;
begin
  if tg_table_name='project_members' then
    if tg_op='INSERT' then
      perform public._queue_workforce_replan(new.employee_id,new.project_id);
    elsif old.active is distinct from new.active then
      perform public._queue_workforce_replan(new.employee_id,new.project_id);
    end if;
  elsif tg_table_name='project_plan_preferences' then
    if tg_op<>'INSERT' then perform public._queue_workforce_replan(old.employee_id,old.project_id); end if;
    if tg_op<>'DELETE' then perform public._queue_workforce_replan(new.employee_id,new.project_id); end if;
  else
    if (old.planned_hours,old.prior_hours,old.start_date,old.deadline,old.status,old.pm_id)
        is distinct from (new.planned_hours,new.prior_hours,new.start_date,new.deadline,new.status,new.pm_id) then
      for person in select m.employee_id from public.project_members m where m.project_id=new.id and m.active
        union select old.pm_id where old.pm_id is not null
        union select new.pm_id where new.pm_id is not null
      loop perform public._queue_workforce_replan(person,new.id); end loop;
    end if;
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end $$;
revoke all on function public._queue_related_project_changes() from public,anon,authenticated,service_role;
drop trigger if exists zz_queue_related_members on public.project_members;
create trigger zz_queue_related_members after insert or update of active on public.project_members
for each row execute function public._queue_related_project_changes();
drop trigger if exists zz_queue_related_preferences on public.project_plan_preferences;
create constraint trigger zz_queue_related_preferences after insert or update or delete on public.project_plan_preferences
deferrable initially deferred for each row execute function public._queue_related_project_changes();
drop trigger if exists zz_queue_related_projects on public.projects;
create trigger zz_queue_related_projects after update of planned_hours,prior_hours,start_date,deadline,status,pm_id on public.projects
for each row execute function public._queue_related_project_changes();

create or replace function public.project_replan_pending(p_project uuid)
returns boolean language plpgsql stable security definer set search_path='' as $$
begin
  if not public.is_member() or not public.can_manage_project(p_project) then raise exception 'Not allowed.'; end if;
  return exists(select 1 from public.project_replan_queue q where q.project_id=p_project);
end $$;
revoke all on function public.project_replan_pending(uuid) from public,anon,authenticated,service_role;
grant execute on function public.project_replan_pending(uuid) to authenticated;

-- One job per transaction. Lock the project before the planner's global advisory
-- lock, as in 0031; never hold multiple project locks across jobs.
-- A revision change during processing leaves the job queued for the next run.
create or replace function public.process_next_project_replan()
returns boolean language plpgsql security definer set search_path='' as $$
declare pr uuid; rev bigint;
begin
  select q.project_id into pr from public.project_replan_queue q
    order by q.queued_at,q.project_id limit 1;
  if not found then return false; end if;
  perform 1 from public.projects p where p.id=pr for update;
  select revision into rev from public.project_replan_queue where project_id=pr;
  if not found then return true; end if;
  perform public._rebalance_project_plan(pr);
  delete from public.project_replan_queue where project_id=pr and revision=rev;
  return true;
end $$;
revoke all on function public.process_next_project_replan() from public,anon,authenticated,service_role;
grant execute on function public.process_next_project_replan() to service_role;

-- Manual refresh uses the same planner and acknowledges the queue revision it saw.
create or replace function public.rebalance_project_plan(p_project uuid)
returns void language plpgsql security definer set search_path='' as $$
declare rev bigint;
begin
  if not public.can_manage_project(p_project) then raise exception 'Not allowed.'; end if;
  perform 1 from public.projects p where p.id=p_project and p.status='active' for update;
  if not found then raise exception 'Reactivate the project before planning work.'; end if;
  select revision into rev from public.project_replan_queue where project_id=p_project;
  perform public._rebalance_project_plan(p_project);
  delete from public.project_replan_queue where project_id=p_project and revision=rev;
  perform public._audit('Project plan rebalanced',format('Project %s',p_project));
end $$;
revoke all on function public.rebalance_project_plan(uuid) from public,anon;
grant execute on function public.rebalance_project_plan(uuid) to authenticated;
-- Forecast minutes are not payroll/entitlement snapshots. A future approved full or
-- half day blocks the *current effective* working session. Historical absence records
-- remain untouched, as do leave consumption and payroll data.
create or replace function public._capacity_leave_minutes(p_user uuid,p_date date)
returns integer language sql stable security definer set search_path='' as $$
  select least(public.employee_working_minutes(p_user,p_date),
    case when p_date<public.org_today() then public.employee_leave_minutes(p_user,p_date)
    else coalesce((select sum(public._leave_session_minutes(p_user,p_date,l.half))::int
      from public.leave_requests l where l.user_id=p_user and l.status='approved'
      and p_date between l.start_date and l.end_date),0) end);
$$;
revoke all on function public._capacity_leave_minutes(uuid,date) from public,anon,authenticated,service_role;

create or replace function public._rebalance_project_plan(p_project uuid)
returns void language plpgsql security definer set search_path='' as $$
declare pr public.projects; d date:=public.org_today(); first_day date; last_day date; w date;
  historical bigint; approved bigint; remaining bigint; week_used bigint;
begin
  select * into pr from public.projects where id=p_project for update;
  if not found or pr.status<>'active' then return; end if;
  perform pg_advisory_xact_lock(hashtextextended('stl:fixed-budget-planner',0));

  -- Old future generated rows have no history. Legacy manual rows are kept as ended
  -- records; a generated row crossing today retains its earlier days.
  delete from public.project_allocations where project_id=p_project and daily_minutes is not null and from_date>=d;
  update public.project_allocations set ended_on=d
   where project_id=p_project and to_date>=d and (ended_on is null or ended_on>d);

  select coalesce(sum(public._allocation_day_minutes(a,g::date)),0) into historical
  from public.project_allocations a
  cross join lateral generate_series(a.from_date,least(a.to_date,d-1,coalesce(a.ended_on-1,a.to_date)),interval '1 day') g
  where a.project_id=p_project and a.from_date<d;
  select coalesce(sum(extract(epoch from (t.end_time-t.start_time))/60-t.break_min),0)::bigint into approved
  from public.time_entries t where t.project_id=p_project and t.status='approved';
  -- Past plan and actual may cover the same work: take the greater, not their sum.
  remaining:=greatest(0,round((pr.planned_hours-pr.prior_hours)*60)::bigint-greatest(historical,approved));
  if remaining=0 then return; end if;
  if not exists(select 1 from public.profiles e
    left join public.project_plan_preferences pref on pref.project_id=p_project and pref.employee_id=e.id
    where e.active and e.tracks_time and public._has_personal_workflow(e.id)
      and coalesce(pref.weekly_hours,80)>0
      and (exists(select 1 from public.project_members m where m.project_id=p_project and m.employee_id=e.id and m.active)
           or (e.id=pr.pm_id and pref.employee_id is not null))) then return; end if;

  first_day:=greatest(d,coalesce(pr.start_date,d));
  -- Bounded to two years per planning run, even if the deadline is unset.
  last_day:=least(coalesce(pr.deadline,first_day+730),first_day+730);
  if last_day<first_day then return; end if;
  w:=first_day-(extract(isodow from first_day)::int-1);
  while w<=last_day and remaining>0 loop
    with people as (
      select e.id,pref.weekly_hours,pref.from_date,pref.to_date,coalesce(pref.note,'') note
      from public.profiles e left join public.project_plan_preferences pref on pref.project_id=p_project and pref.employee_id=e.id
      where e.active and e.tracks_time and public._has_personal_workflow(e.id)
        and coalesce(pref.weekly_hours,80)>0
        and (exists(select 1 from public.project_members m where m.project_id=p_project and m.employee_id=e.id and m.active)
             or (e.id=pr.pm_id and pref.employee_id is not null))
    ), raw as (
      select pe.id,g::date plan_date,pe.note,round(coalesce(pe.weekly_hours,80)*60)::int cap,
        greatest(0,public.employee_working_minutes(pe.id,g::date)-public._capacity_leave_minutes(pe.id,g::date)
          -coalesce((select sum(b.minutes)::int from public._allocated_minutes_by_project(pe.id,g::date) b where b.project_id<>p_project),0)
          -- A previously approved record has already consumed part of this working day.
          -- It must not be available a second time for fresh future allocation.
          -coalesce((select sum(extract(epoch from (t.end_time-t.start_time))/60-t.break_min)::int
             from public.time_entries t where t.user_id=pe.id and t.work_date=g::date and t.status='approved'),0)) as free
      from people pe cross join lateral generate_series(greatest(w,first_day,coalesce(pe.from_date,first_day)),
         least(w+6,last_day,coalesce(pe.to_date,last_day)),interval '1 day') g
    ), running as (
      select *,sum(free) over(partition by id order by plan_date) cumulative,sum(free) over(partition by id) total from raw where free>0
    ), limited as (
      -- Limit a person's weekly target while proportionally spreading it over their free days.
      select id,plan_date,note,
        (round(least(cap,total)::numeric*cumulative/total)-round(least(cap,total)::numeric*(cumulative-free)/total))::int free
      from running
    ), shared as (
      select *,sum(free) over(order by id,plan_date) cumulative,sum(free) over() total from limited where free>0
    ), allocated as (
      -- When the last week's capacity exceeds remaining budget, share it proportionally.
      select id,plan_date,note,
        (round(least(remaining,total)::numeric*cumulative/total)-round(least(remaining,total)::numeric*(cumulative-free)/total))::int mins
      from shared
    ), saved as (
      insert into public.project_allocations(project_id,employee_id,from_date,to_date,hours_per_week,note,created_by,daily_minutes)
      select p_project,id,min(plan_date),max(plan_date),round(sum(mins)::numeric/60,2),max(note),auth.uid(),
        jsonb_object_agg(plan_date::text,mins order by plan_date)
      from allocated where mins>0 group by id
      returning daily_minutes
    )
    select coalesce(sum((v.value)::int),0) into week_used from saved cross join lateral jsonb_each_text(saved.daily_minutes) v;
    remaining:=remaining-week_used;
    w:=w+7;
  end loop;
end $$;

create or replace function public.project_allocation_totals(p_project uuid default null)
returns table(project_id uuid, allocation_id uuid, employee_id uuid, planned_minutes bigint,
  future_minutes bigint, scheduled_minutes bigint, available_minutes bigint, working_days bigint,
  from_date date, to_date date)
language plpgsql stable security definer set search_path = '' as $$
declare me uuid:=auth.uid(); sees_all boolean:=public.is_role('hr','chro'); day_today date:=public.org_today();
begin
  if me is null or not public.is_member() or not (sees_all or public.is_role('pm')) then raise exception 'Not allowed.'; end if;
  if p_project is not null and not public.can_manage_project(p_project) then raise exception 'Not allowed.'; end if;
  return query
  select a.project_id,a.id,a.employee_id,
    coalesce(t.planned,0),coalesce(t.future_plan,0),coalesce(t.scheduled,0),case when sees_all then coalesce(t.available,0) else null end,coalesce(t.days,0),
    a.from_date,least(a.to_date,coalesce(a.ended_on-1,a.to_date))
  from public.project_allocations a join public.projects pr on pr.id=a.project_id
  cross join lateral (
    select sum(x.pm)::bigint planned,sum(x.pm) filter(where x.d>=day_today)::bigint future_plan,
      sum(x.wm)::bigint scheduled,sum(greatest(0,x.wm-public._capacity_leave_minutes(a.employee_id,x.d)))::bigint available,
      count(*) filter(where x.wm>0) days
    from (
      select d::date d,public.employee_working_minutes(a.employee_id,d::date) wm,
        public._allocation_day_minutes(a,d::date) pm
      from generate_series(a.from_date,least(a.to_date,coalesce(a.ended_on-1,a.to_date)),interval '1 day') d
    ) x
  ) t
  where (sees_all or pr.pm_id=me) and (p_project is null or pr.id=p_project)
  order by a.project_id,a.from_date,a.id;
end $$;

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
           public._capacity_leave_minutes(pe.id, g::date)   as lm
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
           public._capacity_leave_minutes(pe.id, g::date)   as lm,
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
           public._capacity_leave_minutes(p.id, p_date) as lm,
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

create or replace function public.utilisation_overview(p_from date, p_to date, p_unit text default 'week')
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  unit text := case when p_unit = 'month' then 'month' else 'week' end;
  today date := public.org_today();
  res jsonb;
begin
  if auth.uid() is null or not public.is_member() or not public.is_role('hr', 'chro', 'ceo') then
    raise exception 'Only HR and leadership can see the utilisation overview.';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then
    raise exception 'Choose a range of at most 13 months.';
  end if;

  with people as (
    select p.id, coalesce(nullif(btrim(p.department), ''), 'Unassigned') as dept
      from public.profiles p
     where p.active and public._has_personal_workflow(p.id)
  ),
  days as (
    select pe.id, pe.dept, g::date as d,
           public.employee_working_minutes(pe.id, g::date) as wm,
           public._capacity_leave_minutes(pe.id, g::date)   as lm,
           public._allocated_minutes(pe.id, g::date)       as am
      from people pe cross join generate_series(p_from, p_to, interval '1 day') g
  ),
  per_person as (
    select d.id, d.dept,
           sum(d.wm)::int                        as scheduled,
           sum(least(d.lm, d.wm))::int           as leave_min,
           sum(greatest(0, d.wm - d.lm))::int    as available,
           sum(d.am)::int                        as planned
      from days d group by d.id, d.dept
  ),
  worked as (
    select t.user_id,
           sum(extract(epoch from (t.end_time - t.start_time)) / 60 - t.break_min)::int as approved_min
      from public.time_entries t join people pe on pe.id=t.user_id
     where t.status = 'approved' and t.work_date between p_from and p_to
     group by t.user_id
  ),
  joined as (
    select pp.*, coalesce(w.approved_min, 0) as worked_min
      from per_person pp left join worked w on w.user_id = pp.id
  ),
  trend_days as (
    select date_trunc(unit, d.d)::date as bucket,
           sum(greatest(0, d.wm - d.lm))::int as available,
           sum(d.wm)::int as scheduled,
           sum(d.am)::int as planned
      from days d group by 1
  ),
  trend_worked as (
    select date_trunc(unit, t.work_date)::date as bucket,
           sum(extract(epoch from (t.end_time - t.start_time)) / 60 - t.break_min)::int as worked
      from public.time_entries t join people pe on pe.id=t.user_id
     where t.status = 'approved' and t.work_date between p_from and p_to
     group by 1
  )
  select jsonb_build_object(
    'from', p_from, 'to', p_to, 'unit', unit, 'today', today,
    'active_employees', (select count(*) from people),
    'scheduled_minutes', (select coalesce(sum(scheduled), 0) from joined),
    'leave_minutes',     (select coalesce(sum(leave_min), 0) from joined),
    'available_minutes', (select coalesce(sum(available), 0) from joined),
    'worked_minutes',    (select coalesce(sum(worked_min), 0) from joined),
    'planned_minutes',   (select coalesce(sum(planned), 0) from joined),
    'overallocated_people', (select count(*) from joined where planned > available),
    'overallocated_minutes', (select coalesce(sum(greatest(0, planned - available)), 0) from joined),
    'people_without_plan', (select count(*) from joined where planned = 0),
    'by_department', coalesce((
      select jsonb_agg(jsonb_build_object(
               'department', dept, 'people', people_n, 'scheduled', scheduled, 'available', available,
               'worked', worked_min, 'planned', planned, 'leave', leave_min)
             order by available desc, dept)
        from (select dept, count(*) as people_n, sum(scheduled) as scheduled, sum(available) as available,
                     sum(worked_min) as worked_min, sum(planned) as planned, sum(leave_min) as leave_min
                from joined group by dept) x), '[]'::jsonb),
    'trend', coalesce((
      select jsonb_agg(jsonb_build_object(
               'bucket', td.bucket, 'scheduled', td.scheduled, 'available', td.available,
               'planned', td.planned, 'worked', coalesce(tw.worked, 0))
             order by td.bucket)
        from trend_days td left join trend_worked tw on tw.bucket = td.bucket), '[]'::jsonb),
    'upcoming_leave', coalesce((
      select jsonb_build_object(
               'people', count(distinct r.user_id),
               'minutes', coalesce(sum(r.leave_minutes), 0),
               'days', coalesce(sum(case when r.leave_session = 'full' then 1 else 0.5 end), 0))
        from (
          select pe.id user_id,g::date work_date,
            public._capacity_leave_minutes(pe.id,g::date) leave_minutes,
            case when public._capacity_leave_minutes(pe.id,g::date)>=public.employee_working_minutes(pe.id,g::date)
              then 'full' else 'half' end leave_session
          from people pe cross join generate_series(today,today+30,interval '1 day') g
        ) r where r.leave_minutes>0), '{}'::jsonb),
    'pending_leave_minutes', coalesce((
      select sum(public._leave_session_minutes(l.user_id, g::date, l.half))::int
        from public.leave_requests l
        join public.profiles p on p.id = l.user_id and p.active
        cross join generate_series(greatest(l.start_date, p_from), least(l.end_date, p_to), interval '1 day') g
       where l.status = 'pending'), 0),
    'timesheets_waiting', (select count(*) from public.daily_timesheets s
                            where s.status = 'submitted' and s.work_date between p_from and p_to)
  ) into res;
  return res;
end $$;
-- Minimise the administrative audit entry; the confirmed timesheet retains the employee-entered work description.
create or replace function public.accept_timesheet_suggestion(
  p_id uuid, p_project uuid, p_task text, p_description text,
  p_start time, p_end time, p_break int default 0, p_outside_note text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  uid  uuid := auth.uid();
  s    public.timesheet_suggestions;
  clash record;
  eid  uuid;
  sheet_status public.entry_status;
begin
  if uid is null or not public.is_member() then raise exception 'Not allowed.'; end if;

  perform public._lock_worktime(uid);

  select * into s from public.timesheet_suggestions where id = p_id and user_id = uid for update;
  if not found then raise exception 'SUGGESTION_GONE: This suggestion no longer exists.'; end if;
  if s.status = 'accepted'  then raise exception 'SUGGESTION_ACCEPTED: This suggestion was already accepted. Nothing was added again.'; end if;
  if s.status = 'dismissed' then raise exception 'SUGGESTION_DISMISSED: This suggestion was dismissed.'; end if;
  if s.status = 'withdrawn' then
    if s.provider = 'jira' then raise exception 'SUGGESTION_WITHDRAWN: This Jira item is no longer in Jira for this day (the worklog or activity was removed or moved).'; end if;
    raise exception 'SUGGESTION_WITHDRAWN: This meeting is no longer in your calendar for this day (it was cancelled, declined or moved).';
  end if;

  if p_start is null or p_end is null or p_end <= p_start then
    raise exception 'The end time must be later than the start time.';
  end if;


  select e.start_time, e.end_time into clash from public.time_entries e
   where e.user_id = uid and e.work_date = s.work_date and e.start_time < p_end and e.end_time > p_start
   limit 1;
  if found then
    raise exception 'SUGGESTION_OVERLAP_ENTRY: This overlaps a timesheet entry you already have (%–%). Change the times or edit the existing entry first.',
      to_char(clash.start_time, 'HH24:MI'), to_char(clash.end_time, 'HH24:MI');
  end if;

  select x.event_title, x.start_time, x.end_time into clash from public.timesheet_suggestions x
   where x.user_id = uid and x.id <> s.id and x.work_date = s.work_date and x.status = 'pending'
     and x.start_time < p_end and x.end_time > p_start
   order by x.start_time limit 1;
  if found then
    raise exception 'SUGGESTION_OVERLAP_SUGGESTION: This overlaps another suggested meeting (% %–%). Dismiss one of them or change the times, so the same period is not counted twice.',
      coalesce(nullif(clash.event_title, ''), 'meeting'), to_char(clash.start_time, 'HH24:MI'), to_char(clash.end_time, 'HH24:MI');
  end if;

  -- A submitted day's normal 30-minute window must not auto-submit an accepted suggestion.
  -- submit_timesheet_day uses the same per-person lock, so this check is atomic with submission.
  if not public.timesheet_day_editable(uid, s.work_date) then
    raise exception 'This timesheet can no longer be edited.';
  end if;
  select status into sheet_status from public.daily_timesheets
   where user_id = uid and work_date = s.work_date for update;
  if sheet_status is not null and sheet_status not in ('draft', 'changes') then
    raise exception 'SUGGESTION_DRAFT_REQUIRED: Suggestions can only be added to a draft or a day returned for changes. This day has already been submitted or reviewed.';
  end if;

  insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min, outside_dates_note)
  values (uid, s.work_date, p_project, coalesce(p_task, ''), coalesce(p_description, ''), p_start, p_end, coalesce(p_break, 0), nullif(p_outside_note, ''))
  returning id into eid;

  update public.timesheet_suggestions
     set status = 'accepted', accepted_time_entry_id = eid, decided_at = now(), updated_at = now()
   where id = s.id;

  insert into public.audit_logs(actor_id, actor_name, action, detail)
  values (uid, (select full_name from public.profiles where id = uid),
          case when s.provider = 'jira' then 'Jira suggestion accepted' else 'Calendar suggestion accepted' end,
          format('Confirmed entry %s for %s (not submitted)', eid, s.work_date));
  return eid;
end $$;

insert into public.project_replan_queue(project_id)
select p.id from public.projects p where p.status='active' and
  (exists(select 1 from public.project_members m where m.project_id=p.id and m.active)
   or exists(select 1 from public.project_allocations a where a.project_id=p.id and a.to_date>=public.org_today()))
on conflict(project_id) do nothing;
commit;
notify pgrst,'reload schema';
