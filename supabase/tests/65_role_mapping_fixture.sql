-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- Runs AFTER 0008 and BEFORE 0009, as the database owner (auth.uid() null).
--
-- 1. Plays the role of the operator: writes the reviewed account mapping for
--    every ACTIVE Leadership / Admin test account (isolated fixtures — no real
--    people). Production must write its own reviewed mapping.
-- 2. Seeds legacy PENDING requests on the old routes (Manager/PM -> HR,
--    HR -> line manager) so 0009's pending-request migration can be checked.
-- 3. Snapshots history so 0009 can be checked for preservation.
-- =====================================================================
do $guard$
begin
  if to_regclass('test.results') is null
     or exists (select 1 from pg_roles where rolname in ('supabase_admin', 'supabase_auth_admin')) then
    raise exception 'Run this file only against the temporary local test database.';
  end if;
end $guard$;

select test.logout();

-- ---------------------------------------------------------------- 0009 must refuse to run without a mapping
create table test.pre0008_legacy as
select id, email, role::text as role, active from public.profiles where role::text in ('leadership', 'admin');

-- ---------------------------------------------------------------- 1. operator-reviewed mapping (fixtures)
--   Lena Leader (leadership) -> CEO
--   Ada Admin   (admin)      -> CHRO, approver Lena
--   Al Admin06  (admin)      -> HR,   approver Ada
--   plus corrected reporting lines for two existing accounts:
--   Mona Manager -> approver Ada (CHRO); Hana HR -> approver Ada (CHRO)
insert into public.role_migration_plan(profile_id, new_role, new_manager_id, reviewed_by, note) values
 ('00000000-0000-0000-0000-0000000000b1', 'ceo',     null,                                   'Test operator', 'fixture'),
 ('00000000-0000-0000-0000-00000000000a', 'chro',    '00000000-0000-0000-0000-0000000000b1', 'Test operator', 'fixture'),
 ('06000000-0000-0000-0000-00000000000a', 'hr',      '00000000-0000-0000-0000-00000000000a', 'Test operator', 'fixture'),
 ('00000000-0000-0000-0000-0000000000c1', 'manager', '00000000-0000-0000-0000-00000000000a', 'Test operator', 'fixture'),
 ('00000000-0000-0000-0000-0000000000a1', 'hr',      '00000000-0000-0000-0000-00000000000a', 'Test operator', 'fixture');

-- ---------------------------------------------------------------- 2. legacy pending requests (old 0005 routing)
-- inserted as owner, so the 0005-era trigger assigns the OLD route
insert into public.leave_requests(id, user_id, type, start_date, end_date, reason, status) values
 ('80000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000d2','unpaid','2027-03-01','2027-03-01','Legacy PM leave','pending'),       -- Pete PM   (old: hr)
 ('80000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-0000000000c1','unpaid','2027-03-02','2027-03-02','Legacy manager leave','pending'),  -- Mona Mgr  (old: hr)
 ('80000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-0000000000a1','unpaid','2027-03-03','2027-03-03','Legacy HR leave','pending'),       -- Hana HR   (old: manager)
 ('80000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-0000000000d1','unpaid','2027-03-04','2027-03-04','Legacy PM leave 2','pending'),     -- Pia PM    (old: hr; approver will be invalid)
 ('80000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-0000000000d2','unpaid','2027-03-08','2027-03-08','Approved, to cancel','approved');
-- a manager's request sent back for changes under the old HR route (resubmission must use the new hierarchy)
insert into public.leave_requests(id, user_id, type, start_date, end_date, reason, status) values
 ('80000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-0000000000c1','unpaid','2027-03-09','2027-03-09','Legacy changes','pending');
update public.leave_requests set status = 'changes', decision_note = 'Legacy: please adjust'
 where id = '80000000-0000-0000-0000-000000000006';
insert into public.leave_cancellation_requests(id, leave_request_id, requested_by, request_reason, status, approval_route) values
 ('80000000-0000-0000-0000-0000000000c5','80000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-0000000000d2','Plans changed','pending','hr');
insert into public.daily_timesheets(id, user_id, work_date, status, submitted_at, last_submitted_at, edit_until, approval_route) values
 ('80000000-0000-0000-0000-0000000000d1','00000000-0000-0000-0000-0000000000d2','2026-11-19','submitted', now(), now(), now(), 'hr');
insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min, status) values
 ('00000000-0000-0000-0000-0000000000d2','2026-11-19','10000000-0000-0000-0000-000000000002','Plan','Legacy PM work','09:00','11:00',0,'submitted');

create table test.pre0008_pending as
select 'leave'::text as kind, id, user_id, approval_route, status::text as status from public.leave_requests where status = 'pending'
union all select 'timesheet', id, user_id, approval_route, status::text from public.daily_timesheets where status = 'submitted'
union all select 'cancellation', id, requested_by, approval_route, status from public.leave_cancellation_requests where status = 'pending';

-- ---------------------------------------------------------------- 3. preservation snapshots
create table test.pre0008_profiles as select id, email, full_name, created_at from public.profiles;
create table test.pre0008_final_leave as
select id, user_id, status::text as status, decided_by, decided_at, decision_note, approval_route, submitted_at, days
from public.leave_requests where status in ('approved', 'rejected', 'changes', 'cancelled');
create table test.pre0008_final_sheets as
select id, user_id, work_date, status::text as status, reviewed_by, reviewed_at, review_note, approval_route, resubmissions
from public.daily_timesheets where status in ('approved', 'rejected', 'changes');
create table test.pre0008_leave_history as select * from public.leave_history;
create table test.pre0008_ts_reviews as select * from public.timesheet_reviews;
create table test.pre0008_counts as
select (select count(*) from public.notifications) as notifications,
       (select count(*) from public.audit_logs) as audit,
       (select count(*) from public.project_members) as members,
       (select count(*) from public.leave_time_records) as ltr,
       (select count(*) from public.time_leave_conflicts) as conflicts,
       (select count(*) from public.employee_work_schedules) as schedules,
       (select count(*) from auth.users) as auth_users;
grant select on all tables in schema test to authenticated;
