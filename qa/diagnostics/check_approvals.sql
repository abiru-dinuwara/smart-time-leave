-- READ-ONLY check: why a Manager does not see leave / timesheet approvals.
-- Paste into the Supabase SQL editor and run. It changes nothing.

-- 1. Who is each test account's approver?  For the Manager to see their requests,
--    Employee and Team Leader must show approver = the Manager, approver_active = true.
select p.full_name, p.email, p.role, p.active,
       m.full_name as approver, m.email as approver_email, m.role as approver_role, m.active as approver_active
from public.profiles p
left join public.profiles m on m.id = p.manager_id
order by p.role, p.full_name;

-- 2. Recent leave requests and their status. Only 'pending' ones reach the approver
--    ('draft' = saved but never submitted).
select p.full_name, l.type, l.start_date, l.end_date, l.status, l.approval_route, l.created_at
from public.leave_requests l
join public.profiles p on p.id = l.user_id
order by l.created_at desc
limit 20;

-- 3. Recent daily timesheets. Only 'submitted' ones reach the approver.
select p.full_name, d.work_date, d.status
from public.daily_timesheets d
join public.profiles p on p.id = d.user_id
order by d.work_date desc
limit 20;
