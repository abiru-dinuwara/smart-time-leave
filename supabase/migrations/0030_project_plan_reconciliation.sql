-- All-date project plan totals, independent of the fixed lifetime effort budget.
-- Apply after 0029. Shares the exact daily distribution used by capacity and effort reports.
begin;
do $$ begin
  if to_regprocedure('public.executive_project_catalog()') is null then
    raise exception 'Apply migrations 0028 and 0029 first.';
  end if;
end $$;

create or replace function public._plan_day_minutes(p_hours numeric, p_days smallint[], p_date date)
returns integer language sql immutable set search_path = '' as $$
  select case when cardinality(p_days)>0 and extract(isodow from p_date)::smallint=any(p_days)
    then (round(p_hours*60*(select count(*) from unnest(p_days) d where d<=extract(isodow from p_date))/cardinality(p_days))
        - round(p_hours*60*(select count(*) from unnest(p_days) d where d<extract(isodow from p_date))/cardinality(p_days)))::int
    else 0 end;
$$;
revoke all on function public._plan_day_minutes(numeric,smallint[],date) from public, anon, authenticated;

create or replace function public._allocated_minutes_by_project(p_user uuid, p_date date)
returns table(project_id uuid, minutes integer)
language plpgsql stable security definer set search_path = '' as $$
declare s public.work_schedule;
begin
  if public.employee_working_minutes(p_user,p_date)<=0 then return; end if;
  s:=public.get_employee_work_schedule(p_user,p_date);
  return query select a.project_id,sum(public._plan_day_minutes(a.hours_per_week,s.work_days,p_date))::int
  from public.project_allocations a
  where a.employee_id=p_user and p_date between a.from_date and a.to_date
    and (a.ended_on is null or p_date<a.ended_on)
  group by a.project_id;
end $$;
revoke all on function public._allocated_minutes_by_project(uuid,date) from public, anon, authenticated;

-- Include future and historical allocation periods, even if not in the visible week.
-- Return one row per saved allocation. No names or other-project commitments are exposed.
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
        case when public.employee_working_minutes(a.employee_id,d::date)>0 then
          public._plan_day_minutes(a.hours_per_week,(public.get_employee_work_schedule(a.employee_id,d::date)).work_days,d::date)
        else 0 end pm
      from generate_series(a.from_date,least(a.to_date,coalesce(a.ended_on-1,a.to_date)),interval '1 day') d
    ) x
  ) t
  where (sees_all or pr.pm_id=me) and (p_project is null or pr.id=p_project)
  order by a.project_id,a.from_date,a.id;
end $$;
revoke all on function public.project_allocation_totals(uuid) from public, anon;
grant execute on function public.project_allocation_totals(uuid) to authenticated;
commit;
notify pgrst,'reload schema';
