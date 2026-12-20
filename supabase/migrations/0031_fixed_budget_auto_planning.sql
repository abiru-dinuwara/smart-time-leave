-- 0031: schedule one fixed project budget across the assigned team.
-- Apply after 0030. Past work and past plans are retained; future plans are regenerated.
begin;
do $$ begin
  if to_regprocedure('public.project_allocation_totals(uuid)') is null then
    raise exception 'Apply database updates through 0030 first.';
  end if;
end $$;

-- A weekly allocation can store exact daily minutes, including a partial final week.
-- NULL means a legacy rate-based allocation. The generated maps are only written by RPCs.
alter table public.project_allocations add column if not exists daily_minutes jsonb;
create table if not exists public.project_plan_preferences (
  project_id uuid not null references public.projects(id) on delete cascade,
  employee_id uuid not null references public.profiles(id) on delete cascade,
  weekly_hours numeric(5,2) not null check (weekly_hours between 0 and 80),
  from_date date,
  to_date date,
  note text not null default '' check (char_length(note)<=200),
  primary key(project_id,employee_id),
  check (from_date is null or to_date is null or from_date<=to_date)
);
alter table public.project_plan_preferences enable row level security;
revoke all on public.project_plan_preferences from public,anon,authenticated;
grant select on public.project_plan_preferences to authenticated;
grant select,insert,update,delete on public.project_plan_preferences to service_role;
drop policy if exists plan_preferences_read on public.project_plan_preferences;
create policy plan_preferences_read on public.project_plan_preferences for select to authenticated
using (public.can_manage_project(project_id));

create or replace function public._allocation_day_minutes(a public.project_allocations, p_date date)
returns integer language plpgsql stable security definer set search_path='' as $$
begin
  if p_date<a.from_date or p_date>a.to_date or (a.ended_on is not null and p_date>=a.ended_on) then return 0; end if;
  if a.daily_minutes is not null then return coalesce((a.daily_minutes->>p_date::text)::integer,0); end if;
  if public.employee_working_minutes(a.employee_id,p_date)<=0 then return 0; end if;
  return public._plan_day_minutes(a.hours_per_week,(public.get_employee_work_schedule(a.employee_id,p_date)).work_days,p_date);
end $$;
revoke all on function public._allocation_day_minutes(public.project_allocations,date) from public,anon,authenticated;

create or replace function public._allocated_minutes_by_project(p_user uuid,p_date date)
returns table(project_id uuid,minutes integer) language sql stable security definer set search_path='' as $$
  select a.project_id,sum(public._allocation_day_minutes(a,p_date))::integer
  from public.project_allocations a
  where a.employee_id=p_user and p_date between a.from_date and a.to_date and (a.ended_on is null or p_date<a.ended_on)
  group by a.project_id
$$;
revoke all on function public._allocated_minutes_by_project(uuid,date) from public,anon,authenticated;

-- Shared planner. Locks the project, then serialises planning across projects to avoid
-- two concurrent schedulers booking the same free capacity. No timesheets or budget writes.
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
        greatest(0,public.employee_working_minutes(pe.id,g::date)-public.employee_leave_minutes(pe.id,g::date)
          -coalesce((select sum(b.minutes)::int from public._allocated_minutes_by_project(pe.id,g::date) b where b.project_id<>p_project),0)) as free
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
revoke all on function public._rebalance_project_plan(uuid) from public,anon,authenticated;

create or replace function public.rebalance_project_plan(p_project uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
  if not public.can_manage_project(p_project) then raise exception 'Not allowed.'; end if;
  if not exists(select 1 from public.projects p where p.id=p_project and p.status='active') then raise exception 'Reactivate the project before planning work.'; end if;
  perform public._rebalance_project_plan(p_project);
  perform public._audit('Project plan rebalanced',format('Project %s',p_project));
end $$;
revoke all on function public.rebalance_project_plan(uuid) from public,anon;
grant execute on function public.rebalance_project_plan(uuid) to authenticated;

-- Optional weekly cap/date window; null hours resets to the employee's schedule.
-- A zero cap pauses planned work while retaining membership and actual time access.
create or replace function public.set_project_plan_preference(p_project uuid,p_employee uuid,p_hours numeric,
  p_from date default null,p_to date default null,p_note text default '')
returns uuid language plpgsql security definer set search_path='' as $$
declare pr public.projects;
begin
  if not public.can_manage_project(p_project) then raise exception 'Not allowed.'; end if;
  select * into pr from public.projects where id=p_project for update;
  if not found or pr.status<>'active' then raise exception 'Reactivate the project before planning work.'; end if;
  if not exists(select 1 from public.profiles e where e.id=p_employee and e.active and e.tracks_time and public._has_personal_workflow(e.id))
    then raise exception 'ALLOCATION_NOT_EMPLOYEE: That person does not keep a timesheet.'; end if;
  if p_employee is distinct from pr.pm_id and not exists(select 1 from public.project_members m where m.project_id=p_project and m.employee_id=p_employee and m.active)
    then raise exception 'ALLOCATION_NOT_MEMBER: Add the person to the project team first.'; end if;
  if p_hours is null then
    delete from public.project_plan_preferences where project_id=p_project and employee_id=p_employee;
  else
    if p_hours<0 or p_hours>80 or mod(p_hours,0.5)<>0 then raise exception 'Weekly hours must be between 0 and 80 in half-hour steps.'; end if;
    if p_from is not null and p_to is not null and p_to<p_from then raise exception 'Check the plan dates.'; end if;
    if (pr.start_date is not null and p_from<pr.start_date) or (pr.deadline is not null and p_to>pr.deadline) then raise exception 'Plan dates must be within the project start date and deadline.'; end if;
    insert into public.project_plan_preferences(project_id,employee_id,weekly_hours,from_date,to_date,note)
    values(p_project,p_employee,p_hours,p_from,p_to,left(coalesce(p_note,''),200))
    on conflict(project_id,employee_id) do update set weekly_hours=excluded.weekly_hours,from_date=excluded.from_date,to_date=excluded.to_date,note=excluded.note;
  end if;
  perform public._rebalance_project_plan(p_project);
  perform public._audit('Project planning preference changed',format('Project %s, employee %s',p_project,p_employee));
  return p_employee;
end $$;
revoke all on function public.set_project_plan_preference(uuid,uuid,numeric,date,date,text) from public,anon;
grant execute on function public.set_project_plan_preference(uuid,uuid,numeric,date,date,text) to authenticated;

-- Legacy callable mutation paths cannot bypass the fixed budget.
create or replace function public.set_project_allocation(p_project uuid,p_employee uuid,p_from date,p_to date,p_hours numeric,p_note text default '',p_id uuid default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare rid uuid;
begin
  if not public.can_manage_project(p_project) then raise exception 'Not allowed.'; end if;
  if p_id is not null and not exists(select 1 from public.project_allocations a where a.id=p_id and a.project_id=p_project and a.employee_id=p_employee and a.ended_on is null)
    then raise exception 'That planned work no longer exists.'; end if;
  perform public.set_project_plan_preference(p_project,p_employee,p_hours,p_from,p_to,p_note);
  select a.id into rid from public.project_allocations a where a.project_id=p_project and a.employee_id=p_employee and a.ended_on is null and a.daily_minutes is not null order by a.from_date limit 1;
  if rid is null then raise exception 'No hours could be scheduled. Check the budget, dates and team capacity.'; end if;
  return rid;
end $$;
create or replace function public.remove_project_allocation(p_id uuid)
returns boolean language plpgsql security definer set search_path='' as $$
declare a public.project_allocations;
begin
  if auth.uid() is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  select * into a from public.project_allocations where id=p_id;
  if not found then return false; end if;
  if not public.can_manage_project(a.project_id) then raise exception 'Not allowed.'; end if;
  if a.ended_on is not null or a.to_date<public.org_today() then return false; end if;
  perform public.set_project_plan_preference(a.project_id,a.employee_id,0,null,null,'Paused');
  return true;
end $$;

revoke all on function public.set_project_allocation(uuid,uuid,date,date,numeric,text,uuid) from public,anon;
revoke all on function public.remove_project_allocation(uuid) from public,anon;
grant execute on function public.set_project_allocation(uuid,uuid,date,date,numeric,text,uuid),public.remove_project_allocation(uuid) to authenticated;

-- Assignment/unassignment is already transactional and checks permission. Trigger
-- runs in the very same transaction, including when the team is changed by HR/CHRO.
create or replace function public._replan_on_project_member_change() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if tg_op='UPDATE' then
    if old.active=new.active then return new; end if;
    if not new.active then delete from public.project_plan_preferences where project_id=new.project_id and employee_id=new.employee_id; end if;
  end if;
  perform public._rebalance_project_plan(new.project_id);
  return new;
end $$;
revoke all on function public._replan_on_project_member_change() from public,anon,authenticated;
drop trigger if exists replan_on_member_change on public.project_members;
create trigger replan_on_member_change after insert or update of active on public.project_members
for each row execute function public._replan_on_project_member_change();

-- Generated future plans can be recalculated after a project date edit rather than block it.
drop trigger if exists project_dates_match_plans on public.projects;
create or replace function public._replan_on_project_change() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if new.status='active' and (new.planned_hours,new.prior_hours,new.start_date,new.deadline,new.status,new.pm_id)
    is distinct from (old.planned_hours,old.prior_hours,old.start_date,old.deadline,old.status,old.pm_id) then
    perform public._rebalance_project_plan(new.id);
  end if;
  return new;
end $$;
revoke all on function public._replan_on_project_change() from public,anon,authenticated;
drop trigger if exists replan_on_project_change on public.projects;
create trigger replan_on_project_change after update of planned_hours,prior_hours,start_date,deadline,status,pm_id on public.projects
for each row execute function public._replan_on_project_change();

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
      sum(x.wm)::bigint scheduled,sum(greatest(0,x.wm-public.employee_leave_minutes(a.employee_id,x.d)))::bigint available,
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
revoke all on function public.project_allocation_totals(uuid) from public, anon;
grant execute on function public.project_allocation_totals(uuid) to authenticated;

-- Upgrade active projects once, replacing future legacy plans with automatic plans.
-- Retain old manual targets as optional weekly caps (latest future plan per person).
-- Do not carry old date windows forward: new plans respect the project's dates.
insert into public.project_plan_preferences(project_id,employee_id,weekly_hours,note)
select distinct on(a.project_id,a.employee_id) a.project_id,a.employee_id,a.hours_per_week,a.note
from public.project_allocations a join public.projects p on p.id=a.project_id
where p.status='active' and a.daily_minutes is null and a.ended_on is null and a.to_date>=public.org_today()
order by a.project_id,a.employee_id,a.updated_at desc,a.id
on conflict(project_id,employee_id) do nothing;
do $$ declare r record; begin
  for r in select p.id from public.projects p where p.status='active'
    and (exists(select 1 from public.project_members m where m.project_id=p.id and m.active)
      or exists(select 1 from public.project_plan_preferences pref where pref.project_id=p.id))
    and not exists(select 1 from public.project_allocations a where a.project_id=p.id and a.daily_minutes is not null and a.ended_on is null and a.to_date>=public.org_today())
    order by p.created_at,p.id
  loop perform public._rebalance_project_plan(r.id); end loop;
end $$;
commit;
notify pgrst,'reload schema';
