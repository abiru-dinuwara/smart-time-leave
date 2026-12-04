-- Run as a trusted operator. Read-only before and after 0011.
begin read only;

select '0011 work and leave revision functions' as check_name,
       to_regprocedure('public.decide_leave(uuid,text,text,uuid)') is not null
       and to_regprocedure('public.decide_timesheet_day(uuid,date,text,text,uuid)') is not null
       and to_regprocedure('public.decide_leave(uuid,text,text,jsonb)') is null
       and to_regprocedure('public.decide_timesheet_day(uuid,date,text,text)') is null as ok;

-- IDs only. Investigate flagged rows using the authoritative history and source records.
select issue, record_id
from (
  select 'Leave date or reason' as issue, id as record_id from public.leave_requests
  where not isfinite(start_date) or not isfinite(end_date) or end_date < start_date
     or case when isfinite(start_date) and isfinite(end_date) then end_date - start_date > 400 else true end or char_length(reason) > 1000
     or (status = 'pending' and reason !~ '[^[:space:]]')
     or (half <> 'none' and start_date <> end_date)
  union all
  select 'Time-entry limits', id from public.time_entries
  where char_length(task) > 200 or char_length(description) > 1000 or break_min > 600
     or task !~ '[^[:space:]]' or description !~ '[^[:space:]]'
  union all
  select 'Project dates or fields', id from public.projects
  where deadline < start_date or not isfinite(start_date) or not isfinite(deadline)
     or name !~ '[^[:space:]]' or char_length(name) > 120 or char_length(description) > 1000
     or planned_hours = 'NaN'::numeric or prior_hours = 'NaN'::numeric
  union all
  select 'Profile information or reporting', p.id from public.profiles p
  where p.full_name !~ '[^[:space:]]' or char_length(p.full_name) > 120
    or char_length(p.emp_no) > 40 or char_length(p.department) > 120
    or char_length(p.team) > 120 or char_length(p.position) > 120
    or (p.active and public._required_approver_role(p.role) is not null and public._assigned_approver(p.id) is null)
  union all
  select 'Open work and leave conflict', id from public.time_leave_conflicts where status = 'open'
  union all
  select 'Absence record inconsistency', t.id
  from public.leave_time_records t join public.leave_requests l on l.id = t.leave_request_id
  where t.status = 'active' and (l.status <> 'approved' or t.leave_minutes <= 0
     or t.work_date not between l.start_date and l.end_date
     or t.leave_session <> case when l.half = 'none' then 'full' else l.half end
     or t.user_id <> l.user_id or t.leave_type <> l.type)
  union all
  select 'Approved leave requires historical review', l.id from public.leave_requests l
  where l.status = 'approved' and (
    not exists (select 1 from public.leave_time_records t where t.leave_request_id = l.id and t.status = 'active' and t.leave_minutes > 0)
    or (extract(year from l.start_date) <> extract(year from l.end_date) and (
      l.days <> (select coalesce(sum(case when leave_session = 'full' then 1.0 else 0.5 end), 0)
        from public.leave_time_records t where t.leave_request_id = l.id and t.status = 'active' and t.leave_minutes > 0)
      or exists (select 1 from public.leave_time_records t where t.leave_request_id = l.id and t.historical_estimate)
    ))
  )
  union all
  select 'Duplicate normalised email', p.id from public.profiles p
  where exists (select 1 from public.profiles q where q.id <> p.id and lower(btrim(q.email)) = lower(btrim(p.email)))
) issues
order by issue, record_id;

rollback;
