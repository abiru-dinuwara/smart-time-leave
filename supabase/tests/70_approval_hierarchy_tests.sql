-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0008 regression suite: seven roles + approval hierarchy.
-- Runs against the populated database AFTER 0009 (realistic upgrade from 0007).
-- Numbers in test names refer to docs/UPDATE-0008.md § Test coverage.
-- =====================================================================
do $guard$
begin
  if to_regclass('test.results') is null
     or exists (select 1 from pg_roles where rolname in ('supabase_admin', 'supabase_auth_admin')) then
    raise exception 'Run this test only against the temporary local test database.';
  end if;
end $guard$;

-- Fixture IDs: 08000000-0000-0000-0000-0000000000<xx>
--   f1 CEO (Cyd)   f2 CEO2 (Cy)   c1 CHRO (Cara) -> f1   c2 CHRO2 (Cole) -> f2
--   b1 MGR (Mark) -> c1   b2 MGR2 (Mary) -> c2   b3 MGR3 (Mo) -> c1 (deactivated later)
--   a1 HR (Hope) -> c1    a2 HR2 (Hank, no approver)
--   d1 LEAD (Leo) -> b1   d2 PM (Pat) -> b1
--   e1 EMP (Emma) -> b1   e2 EMP2 (Eli) -> b2   e3 EMP3 (Ivy) -> b3   e4 EMP4 (Noa, none)   e5 PROMO (Pip) -> b1
--   f9 / c9: throwaway CEO / CHRO for the circular-relationship test
create or replace function test.u(p text) returns uuid language sql immutable as $$
  select ('08000000-0000-0000-0000-0000000000' || p)::uuid
$$;
create or replace function test.d(k int) returns date language sql immutable as $$
  select date '2027-02-01' + 7 * k     -- Mondays, far from any fixture holiday
$$;
create or replace function test.lv(p_user uuid, p_start date) returns uuid
language sql stable security definer set search_path = '' as $$
  select id from public.leave_requests where user_id = p_user and start_date = p_start order by created_at desc limit 1
$$;
create or replace function test.route_of(p_leave uuid) returns text
language sql stable security definer set search_path = '' as $$
  select approval_route from public.leave_requests where id = p_leave
$$;
create or replace function test.sheet_route(p_user uuid) returns text
language sql stable security definer set search_path = '' as $$
  select approval_route from public.daily_timesheets where user_id = p_user and work_date = public.org_today()
$$;
create or replace function test.notif(p_user uuid, p_like text) returns int
language sql stable security definer set search_path = '' as $$
  select count(*)::int from public.notifications where user_id = p_user and text like p_like
$$;
create or replace function test.req_leave(p_start date) returns void language sql as $$
  insert into public.leave_requests(user_id, type, start_date, end_date, reason, status)
  values (auth.uid(), 'unpaid', p_start, p_start, 'Test leave', 'pending')
$$;
create or replace function test.log_time(p_start time, p_end time) returns void language sql as $$
  insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min)
  values (auth.uid(), public.org_today(), '08000000-0000-0000-0000-0000000001f1', 'Work', 'Test work', p_start, p_end, 0)
$$;
grant execute on all functions in schema test to authenticated;

\o /dev/null
truncate test.results;

-- ===================================================================== SETUP (trusted operator)
reset role; select test.logout();
insert into auth.users(id, email, raw_user_meta_data) values
 (test.u('f1'), 'ceo@u08.test',   '{"full_name":"Cyd CEO08"}'),
 (test.u('f2'), 'ceo2@u08.test',  '{"full_name":"Cy CEO08b"}'),
 (test.u('c1'), 'chro@u08.test',  '{"full_name":"Cara CHRO08"}'),
 (test.u('c2'), 'chro2@u08.test', '{"full_name":"Cole CHRO08b"}'),
 (test.u('b1'), 'mgr@u08.test',   '{"full_name":"Mark Mgr08"}'),
 (test.u('b2'), 'mgr2@u08.test',  '{"full_name":"Mary Mgr08b"}'),
 (test.u('b3'), 'mgr3@u08.test',  '{"full_name":"Mo Mgr08c"}'),
 (test.u('a1'), 'hr@u08.test',    '{"full_name":"Hope HR08"}'),
 (test.u('a2'), 'hr2@u08.test',   '{"full_name":"Hank HR08b"}'),
 (test.u('d1'), 'lead@u08.test',  '{"full_name":"Leo Lead08"}'),
 (test.u('d2'), 'pm@u08.test',    '{"full_name":"Pat PM08"}'),
 (test.u('e1'), 'emp@u08.test',   '{"full_name":"Emma Emp08"}'),
 (test.u('e2'), 'emp2@u08.test',  '{"full_name":"Eli Emp08b"}'),
 (test.u('e3'), 'emp3@u08.test',  '{"full_name":"Ivy Emp08c"}'),
 (test.u('e4'), 'emp4@u08.test',  '{"full_name":"Noa Emp08d"}'),
 (test.u('e5'), 'emp5@u08.test',  '{"full_name":"Pip Emp08e"}'),
 (test.u('f9'), 'xceo@u08.test',  '{"full_name":"Xen CEO08x"}'),
 (test.u('c9'), 'xchro@u08.test', '{"full_name":"Xia CHRO08x"}');

select test.ok('51 New sign-ups are always Employees (no first-user executive)',
  (select bool_and(role = 'employee') from public.profiles where email like '%@u08.test'));

select test.noerr('Operator provisions CEO',   $$select public.operator_set_role(test.u('f1'), 'ceo')$$);
select test.noerr('Operator provisions CEO2',  $$select public.operator_set_role(test.u('f2'), 'ceo')$$);
select test.noerr('Operator provisions CHRO -> CEO',   $$select public.operator_set_role(test.u('c1'), 'chro', test.u('f1'))$$);
select test.noerr('Operator provisions CHRO2 -> CEO2', $$select public.operator_set_role(test.u('c2'), 'chro', test.u('f2'))$$);
select test.noerr('Manager -> CHRO',   $$select public.operator_set_role(test.u('b1'), 'manager', test.u('c1'))$$);
select test.noerr('Manager2 -> CHRO2', $$select public.operator_set_role(test.u('b2'), 'manager', test.u('c2'))$$);
select test.noerr('Manager3 -> CHRO',  $$select public.operator_set_role(test.u('b3'), 'manager', test.u('c1'))$$);
select test.noerr('HR -> CHRO',        $$select public.operator_set_role(test.u('a1'), 'hr', test.u('c1'))$$);
select test.noerr('HR2 without approver', $$select public.operator_set_role(test.u('a2'), 'hr')$$);
select test.noerr('Team Leader -> Manager', $$select public.operator_set_role(test.u('d1'), 'leader', test.u('b1'))$$);
select test.noerr('Project Manager -> Manager', $$select public.operator_set_role(test.u('d2'), 'pm', test.u('b1'))$$);
select test.noerr('Employees -> Managers', $$select public.operator_set_role(test.u('e1'), 'employee', test.u('b1')),
                                                   public.operator_set_role(test.u('e2'), 'employee', test.u('b2')),
                                                   public.operator_set_role(test.u('e3'), 'employee', test.u('b3')),
                                                   public.operator_set_role(test.u('e5'), 'employee', test.u('b1'))$$);
select test.ok('Provisioning is audited', (select count(*) >= 10 from public.audit_logs where action = 'Role provisioned'));
select test.ok('CEO profile has tracks_time = false and no approver',
  (select not tracks_time and manager_id is null from public.profiles where id = test.u('f1')));

insert into public.projects(id, code, name, pm_id, planned_hours)
values ('08000000-0000-0000-0000-0000000001f1', 'PRJ08', 'Project 08', test.u('d2'), 100);
insert into public.project_members(project_id, employee_id)
select '08000000-0000-0000-0000-0000000001f1', unnest(array[test.u('e1'), test.u('e3'), test.u('e4'), test.u('e5'), test.u('d1'),
                                                            test.u('b1'), test.u('b2'), test.u('a1'), test.u('a2'), test.u('c1')]);

-- ===================================================================== 54 / 29  ROLES
select test.ok('54 Exactly seven active roles are in use by the fixtures',
  (select count(distinct role) from public.profiles where email like '%@u08.test') = 7);
select test.ok('54 Every profile holds one of the seven roles',
  not exists (select 1 from public.profiles where role not in ('employee', 'leader', 'pm', 'manager', 'hr', 'chro', 'ceo')));
select test.err('29 The retired admin role cannot be assigned',
  $$update public.profiles set role = 'admin' where id = test.u('e4')$$, 'retired|profiles_retired_roles_chk');
select test.err('29 The retired leadership role cannot be assigned',
  $$select public.operator_set_role(test.u('e4'), 'leadership')$$, 'retired|profiles_retired_roles_chk');
select test.ok('29 The retired HR route reaches nobody',
  not exists (select 1 from public.profiles p, public._route_approvers(p.id, 'hr') a));
select test.ok('29 No role routes to a retired role or to HR',
  (select bool_and(public._required_approver_role(r) is null or public._required_approver_role(r) in ('manager', 'chro', 'ceo'))
   from unnest(enum_range(null::public.app_role)) r));

-- ===================================================================== 27 / 28  REPORTING RELATIONSHIPS
select test.err('27 An Employee cannot be assigned to a CHRO',
  $$select public.operator_set_role(test.u('e4'), 'employee', test.u('c1'))$$, 'must be assigned to an active Manager');
select test.err('27 A Team Leader cannot be assigned to HR',
  $$select public.operator_set_role(test.u('d1'), 'leader', test.u('a1'))$$, 'must be assigned to an active Manager');
select test.err('27 A Manager cannot be assigned to a CEO',
  $$select public.operator_set_role(test.u('b2'), 'manager', test.u('f1'))$$, 'active CHRO');
select test.err('27 HR cannot be assigned to a Manager',
  $$select public.operator_set_role(test.u('a2'), 'hr', test.u('b1'))$$, 'active CHRO');
select test.err('27 A CHRO cannot be assigned to a Manager',
  $$select public.operator_set_role(test.u('c2'), 'chro', test.u('b1'))$$, 'active CEO');
select test.err('27 The CEO cannot have an approver',
  $$update public.profiles set manager_id = test.u('c1') where id = test.u('f1')$$, 'CEO has no approver');
select test.err('27 Nobody can be their own approver',
  $$update public.profiles set manager_id = id where id = test.u('b1')$$, 'own approver');
select test.noerr('28 setup: throwaway CEO and CHRO', $$select public.operator_set_role(test.u('f9'), 'ceo'),
                                                              public.operator_set_role(test.u('c9'), 'chro', test.u('f9'))$$);
select test.err('28 A circular reporting relationship is rejected',
  $$update public.profiles set role = 'manager', manager_id = test.u('c9') where id = test.u('f9')$$, 'circular');

-- ===================================================================== SUBMISSIONS + SELF-APPROVAL (13)
-- Employee
reset role; select test.login(test.u('e1')); set role authenticated;
select test.noerr('Employee submits leave', $$select test.req_leave(test.d(0))$$);
select test.ok('Employee leave is routed to Manager', test.route_of(test.lv(auth.uid(), test.d(0))) = 'manager');
select test.noerr('Employee logs time', $$select test.log_time('09:00', '12:00')$$);
select test.noerr('Employee submits timesheet', $$select public.submit_timesheet_day(null)$$);
select test.ok('Employee timesheet is routed to Manager', test.sheet_route(auth.uid()) = 'manager');
select test.err('13 Employee cannot approve own leave',
  $$select public.decide_leave(test.lv(auth.uid(), test.d(0)), 'approved', '')$$, 'own');
select test.err('13 Employee cannot approve own timesheet',
  $$select public.decide_timesheet_day(auth.uid(), public.org_today(), 'approved', '')$$, 'own');
select test.err('31 A forged approval route on insert is rejected',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status, approval_route)
    values (auth.uid(), 'unpaid', test.d(20), test.d(20), 'x', 'pending', 'chro')$$, 'permission denied');
select test.err('31 A forged approval route on update is rejected',
  $$update public.leave_requests set approval_route = 'ceo' where user_id = auth.uid()$$, 'permission denied');
update public.leave_requests set status = 'approved' where user_id = auth.uid() and status = 'pending';
select test.ok('32 Direct status update cannot approve own leave (RLS)',
  test.route_of(test.lv(auth.uid(), test.d(0))) = 'manager'
  and (select status from public.leave_requests where id = test.lv(auth.uid(), test.d(0))) = 'pending');
select test.err('32 Direct timesheet status update is refused',
  $$update public.daily_timesheets set status = 'approved' where user_id = auth.uid()$$, 'permission denied');
select test.err('32 Approval history cannot be forged',
  $$insert into public.leave_history(leave_id, action) values (test.lv(auth.uid(), test.d(0)), 'Approved')$$, 'permission denied');

-- Team Leader
reset role; select test.login(test.u('d1')); set role authenticated;
select test.noerr('Team Leader submits leave', $$select test.req_leave(test.d(0))$$);
select test.ok('Team Leader leave is routed to Manager', test.route_of(test.lv(auth.uid(), test.d(0))) = 'manager');
select test.noerr('Team Leader submits a second leave (to be rejected)', $$select test.req_leave(test.d(2))$$);
select test.noerr('Team Leader logs time and submits', $$select test.log_time('09:00', '11:00'), public.submit_timesheet_day(null)$$);
select test.ok('Team Leader timesheet is routed to Manager', test.sheet_route(auth.uid()) = 'manager');
select test.err('13 Team Leader cannot approve own leave',
  $$select public.decide_leave(test.lv(auth.uid(), test.d(0)), 'approved', '')$$, 'own');

-- Project Manager
reset role; select test.login(test.u('d2')); set role authenticated;
select test.noerr('Project Manager submits leave', $$select test.req_leave(test.d(0))$$);
select test.ok('Project Manager leave is routed to Manager (not HR)', test.route_of(test.lv(auth.uid(), test.d(0))) = 'manager');
select test.noerr('Project Manager logs time on own project and submits', $$select test.log_time('09:00', '10:00'), public.submit_timesheet_day(null)$$);
select test.ok('Project Manager timesheet is routed to Manager', test.sheet_route(auth.uid()) = 'manager');
select test.err('13 Project Manager cannot approve own timesheet',
  $$select public.decide_timesheet_day(auth.uid(), public.org_today(), 'approved', '')$$, 'own');

-- Manager
reset role; select test.login(test.u('b1')); set role authenticated;
select test.noerr('Manager submits leave', $$select test.req_leave(test.d(0))$$);
select test.ok('Manager leave is routed to CHRO', test.route_of(test.lv(auth.uid(), test.d(0))) = 'chro');
select test.noerr('Manager logs time and submits', $$select test.log_time('09:00', '10:00'), public.submit_timesheet_day(null)$$);
select test.ok('Manager timesheet is routed to CHRO', test.sheet_route(auth.uid()) = 'chro');
select test.err('13 Manager cannot approve own leave',
  $$select public.decide_leave(test.lv(auth.uid(), test.d(0)), 'approved', '')$$, 'own');

reset role; select test.login(test.u('b2')); set role authenticated;
select test.noerr('Manager2 submits leave and timesheet',
  $$select test.req_leave(test.d(0)), test.log_time('09:00', '10:00'), public.submit_timesheet_day(null)$$);

-- HR
reset role; select test.login(test.u('a1')); set role authenticated;
select test.noerr('HR submits leave', $$select test.req_leave(test.d(0))$$);
select test.ok('HR leave is routed to CHRO (not a Manager)', test.route_of(test.lv(auth.uid(), test.d(0))) = 'chro');
select test.noerr('HR logs time and submits', $$select test.log_time('09:00', '10:00'), public.submit_timesheet_day(null)$$);
select test.ok('HR timesheet is routed to CHRO', test.sheet_route(auth.uid()) = 'chro');
select test.err('13 HR cannot approve own leave',
  $$select public.decide_leave(test.lv(auth.uid(), test.d(0)), 'approved', '')$$, 'own');

-- CHRO
reset role; select test.login(test.u('c1')); set role authenticated;
select test.noerr('CHRO submits leave', $$select test.req_leave(test.d(0))$$);
select test.ok('CHRO leave is routed to CEO', test.route_of(test.lv(auth.uid(), test.d(0))) = 'ceo');
select test.noerr('CHRO logs time and submits', $$select test.log_time('09:00', '10:00'), public.submit_timesheet_day(null)$$);
select test.ok('CHRO timesheet is routed to CEO', test.sheet_route(auth.uid()) = 'ceo');
select test.err('13 CHRO cannot approve own leave',
  $$select public.decide_leave(test.lv(auth.uid(), test.d(0)), 'approved', '')$$, 'own');
select test.err('13 CHRO cannot approve own timesheet',
  $$select public.decide_timesheet_day(auth.uid(), public.org_today(), 'approved', '')$$, 'own');

-- other requesters used later
reset role; select test.login(test.u('e2')); set role authenticated;
select test.noerr('Employee2 (-> Manager2) submits leave', $$select test.req_leave(test.d(0))$$);
reset role; select test.login(test.u('e3')); set role authenticated;
select test.noerr('Employee3 (-> Manager3) submits leave', $$select test.req_leave(test.d(0))$$);
reset role; select test.login(test.u('e5')); set role authenticated;
select test.noerr('Employee5 submits leave (to be promoted later)', $$select test.req_leave(test.d(0))$$);

-- ===================================================================== 26  MISSING APPROVER
reset role; select test.login(test.u('e4')); set role authenticated;
select test.err('26 Missing Manager blocks leave submission',
  $$select test.req_leave(test.d(0))$$, 'do not have an assigned Manager');
select test.noerr('26 A draft can still be saved without an approver',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status)
    values (auth.uid(), 'unpaid', test.d(0), test.d(0), 'x', 'draft')$$);
select test.noerr('26 Time can still be logged without an approver', $$select test.log_time('09:00', '10:00')$$);
select test.err('26 Missing Manager blocks timesheet submission',
  $$select public.submit_timesheet_day(null)$$, 'do not have an assigned Manager');
reset role; select test.login(test.u('a2')); set role authenticated;
select test.err('26 HR without a CHRO cannot submit leave',
  $$select test.req_leave(test.d(0))$$, 'do not have an assigned CHRO');

-- ===================================================================== 33–37  CEO RESTRICTIONS
reset role; select test.login(test.u('f1')); set role authenticated;
select test.err('33 CEO cannot create a leave draft',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status)
    values (auth.uid(), 'unpaid', test.d(0), test.d(0), 'x', 'draft')$$, 'CEO|row-level security');
select test.err('33 CEO cannot submit personal leave',
  $$select test.req_leave(test.d(0))$$, 'CEO|row-level security');
select test.err('34 CEO cannot create a time entry',
  $$select test.log_time('09:00', '10:00')$$, 'CEO|row-level security');
select test.err('35 CEO cannot submit a timesheet',
  $$select public.submit_timesheet_day(null)$$, 'CEO does not have a personal timesheet');
select test.ok('36 CEO timesheet day is never editable (backs the /timesheet route guard)',
  not public.timesheet_day_editable(auth.uid(), public.org_today()));
select test.err('36 CEO cannot request a leave cancellation',
  $$select public.request_leave_cancellation(test.lv(test.u('c1'), test.d(0)), 'x')$$, 'CEO');
select test.ok('CEO team clash preview is empty (no personal leave)',
  (public.team_leave_clash(test.d(0), test.d(0)) ->> 'affected')::int = 0);
reset role; select test.logout();
select test.err('33 Even an operator cannot create leave for a CEO',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, reason, status)
    values (test.u('f1'), 'unpaid', test.d(0), test.d(0), 'x', 'draft')$$, 'CEO does not have personal leave');
select test.err('34 Even an operator cannot create a timesheet for a CEO',
  $$insert into public.daily_timesheets(user_id, work_date) values (test.u('f1'), public.org_today())$$, 'CEO');
update public.profiles set tracks_time = true where id = test.u('f1');
select test.ok('37 CEO can never be switched to required time tracking',
  (select not tracks_time from public.profiles where id = test.u('f1'))
  and not exists (select 1 from public.profiles where role = 'ceo' and tracks_time));
select test.err('37 The data constraint also forbids it',
  $$alter table public.profiles disable trigger profiles_hierarchy;
    update public.profiles set tracks_time = true where id = test.u('f1')$$, 'profiles_ceo_no_time_chk');
alter table public.profiles enable trigger profiles_hierarchy;

-- ===================================================================== 43  NOTIFICATIONS
select test.ok('43 Employee leave notified the assigned Manager',
  test.notif(test.u('b1'), 'Emma Emp08 (Employee) requested%') = 1);
select test.ok('43 Team Leader leave notified the assigned Manager',
  test.notif(test.u('b1'), 'Leo Lead08 (Team Leader) requested%') = 2);
select test.ok('43 Project Manager timesheet notified the assigned Manager',
  test.notif(test.u('b1'), 'Pat PM08 (Project Manager) submitted a timesheet%') = 1);
select test.ok('43 Manager leave notified only the assigned CHRO',
  test.notif(test.u('c1'), 'Mark Mgr08 (Manager) requested%') = 1
  and (select count(*) from public.notifications where text like 'Mark Mgr08 (Manager) requested%') = 1);
select test.ok('43 HR leave notified only the assigned CHRO',
  test.notif(test.u('c1'), 'Hope HR08 (HR) requested%') = 1
  and (select count(*) from public.notifications where text like 'Hope HR08 (HR) requested%') = 1);
select test.ok('43 CHRO leave notified only the assigned CEO (not the other CEO)',
  test.notif(test.u('f1'), 'Cara CHRO08 (CHRO) requested%') = 1 and test.notif(test.u('f2'), 'Cara CHRO08%') = 0);
select test.ok('43 No approval notification went to any HR account',
  not exists (select 1 from public.notifications n join public.profiles p on p.id = n.user_id
              where p.role = 'hr' and n.type = 'approval' and n.text ~ '(Emp|Lead|PM|Mgr|HR|CHRO)08'));
select test.ok('43 The CEO was not notified of lower-level requests',
  not exists (select 1 from public.notifications where user_id in (test.u('f1'), test.u('f2'))
              and text ~ '^(Emma|Leo|Pat|Mark|Mary|Hope|Eli|Ivy|Pip)'));
select test.ok('43 Unassigned Manager not notified of another Manager''s employees',
  test.notif(test.u('b2'), 'Emma Emp08%') = 0 and test.notif(test.u('b2'), 'Leo Lead08%') = 0);

-- ===================================================================== 44  APPROVAL COUNTS + QUEUES
reset role; select test.login(test.u('b1')); set role authenticated;
select test.ok('44 Manager counts = assigned Employee/Team Leader/PM requests (4 leave, 3 timesheets)',
  (select leave_pending = 5 and timesheet_pending = 3 from public.approval_counts()));
select test.ok('44 Manager queue = assigned Employee, Team Leader, PM only',
  (select array_agg(distinct owner_role::text order by owner_role::text) from public.approval_records(p_actionable => true)) = array['employee', 'leader', 'pm']
  and not exists (select 1 from public.approval_records(p_actionable => true) where owner_id not in (test.u('e1'), test.u('d1'), test.u('d2'), test.u('e5'))));
reset role; select test.login(test.u('c1')); set role authenticated;
select test.ok('44 CHRO counts = assigned Manager + HR requests (2 leave, 2 timesheets)',
  (select leave_pending = 2 and timesheet_pending = 2 from public.approval_counts()));
select test.ok('44 CHRO queue = assigned Managers and HR only',
  (select array_agg(distinct owner_id order by owner_id) from public.approval_records(p_actionable => true)) = array[test.u('a1'), test.u('b1')]);
reset role; select test.login(test.u('f1')); set role authenticated;
select test.ok('44 CEO counts = assigned CHRO requests only (1 leave, 1 timesheet)',
  (select leave_pending = 1 and timesheet_pending = 1 from public.approval_counts()));
select test.ok('44 CEO queue and history = CHRO requests only',
  (select bool_and(owner_role = 'chro') from public.approval_records()));
reset role; select test.login(test.u('f2')); set role authenticated;
select test.ok('44 Unassigned CEO has nothing to approve', (select leave_pending + timesheet_pending = 0 from public.approval_counts()));
reset role; select test.login(test.u('a1')); set role authenticated;
select test.ok('44 HR has no actionable approvals', (select leave_pending + timesheet_pending + cancellation_pending + conflict_pending = 0 from public.approval_counts()));
select test.ok('HR keeps read-only organisation history (never decidable)',
  (select count(*) > 0 and bool_and(not can_decide) from public.approval_records(p_limit => 200)));
reset role; select test.login(test.u('d1')); set role authenticated;
select test.ok('44 Team Leader has no approval queue', (select count(*) from public.approval_records()) = 0);
reset role; select test.login(test.u('d2')); set role authenticated;
select test.ok('44 Project Manager has no approval queue', (select count(*) from public.approval_records(p_actionable => true)) = 0);

-- ===================================================================== 14–24  WHO CANNOT APPROVE
reset role; select test.login(test.u('b2')); set role authenticated;
select test.err('14 Unassigned Manager cannot approve an Employee',
  $$select public.decide_leave(test.lv(test.u('e1'), test.d(0)), 'approved', '')$$, 'assigned Manager');
reset role; select test.login(test.u('b1')); set role authenticated;
select test.err('15 Manager cannot approve another Manager''s leave',
  $$select public.decide_leave(test.lv(test.u('b2'), test.d(0)), 'approved', '')$$, 'assigned CHRO');
select test.err('15 Manager cannot approve another Manager''s timesheet',
  $$select public.decide_timesheet_day(test.u('b2'), public.org_today(), 'approved', '')$$, 'assigned CHRO');
select test.err('16 Manager cannot approve HR leave',
  $$select public.decide_leave(test.lv(test.u('a1'), test.d(0)), 'approved', '')$$, 'assigned CHRO');
select test.err('16 Manager cannot approve HR timesheet',
  $$select public.decide_timesheet_day(test.u('a1'), public.org_today(), 'approved', '')$$, 'assigned CHRO');
select test.ok('32 A forged route does not grant authority',
  not public.can_decide_request(test.u('a1'), 'manager') and not public.can_decide_request(test.u('e1'), 'hr'));
update public.leave_requests set status = 'approved' where id = test.lv(test.u('e1'), test.d(0));
select test.ok('32 A Manager cannot approve by updating the row directly (RLS)',
  (select status from public.leave_requests where id = test.lv(test.u('e1'), test.d(0))) = 'pending');
reset role; select test.login(test.u('a1')); set role authenticated;
select test.err('17 HR cannot approve an Employee', $$select public.decide_leave(test.lv(test.u('e1'), test.d(0)), 'approved', '')$$, 'assigned Manager');
select test.err('17 HR cannot approve a Team Leader', $$select public.decide_timesheet_day(test.u('d1'), public.org_today(), 'approved', '')$$, 'assigned Manager');
select test.err('17 HR cannot approve a Manager', $$select public.decide_leave(test.lv(test.u('b1'), test.d(0)), 'approved', '')$$, 'assigned CHRO');
select test.err('17 HR cannot approve another HR user', $$select public.decide_timesheet_day(test.u('b2'), public.org_today(), 'approved', '')$$, 'assigned CHRO');
select test.err('17 HR cannot approve the CHRO', $$select public.decide_leave(test.lv(test.u('c1'), test.d(0)), 'approved', '')$$, 'assigned CEO');
reset role; select test.login('00000000-0000-0000-0000-0000000000a1'); set role authenticated;
select test.err('17 Legacy HR user (old approver) cannot approve a Manager',
  $$select public.decide_leave('80000000-0000-0000-0000-000000000002', 'approved', '')$$, 'assigned CHRO');
reset role; select test.login(test.u('d1')); set role authenticated;
select test.err('18 Team Leader cannot approve an Employee',
  $$select public.decide_leave(test.lv(test.u('e1'), test.d(0)), 'approved', '')$$, 'assigned Manager');
select test.err('18 Team Leader cannot approve an Employee timesheet',
  $$select public.decide_timesheet_day(test.u('e1'), public.org_today(), 'approved', '')$$, 'assigned Manager');
reset role; select test.login(test.u('d2')); set role authenticated;
select test.err('19 Project Manager cannot approve a project member''s leave',
  $$select public.decide_leave(test.lv(test.u('e1'), test.d(0)), 'approved', '')$$, 'assigned Manager');
select test.err('19 Project Manager cannot approve a project member''s timesheet',
  $$select public.decide_timesheet_day(test.u('e1'), public.org_today(), 'approved', '')$$, 'assigned Manager');
reset role; select test.login(test.u('c1')); set role authenticated;
select test.err('20 CHRO cannot approve an Employee', $$select public.decide_leave(test.lv(test.u('e1'), test.d(0)), 'approved', '')$$, 'assigned Manager');
select test.err('20 CHRO cannot approve a Team Leader', $$select public.decide_leave(test.lv(test.u('d1'), test.d(0)), 'approved', '')$$, 'assigned Manager');
select test.err('20 CHRO cannot approve a Project Manager', $$select public.decide_leave(test.lv(test.u('d2'), test.d(0)), 'approved', '')$$, 'assigned Manager');
select test.err('20 CHRO cannot approve an Employee timesheet', $$select public.decide_timesheet_day(test.u('e1'), public.org_today(), 'approved', '')$$, 'assigned Manager');
reset role; select test.login(test.u('c2')); set role authenticated;
select test.err('21 Unassigned CHRO cannot approve a Manager', $$select public.decide_leave(test.lv(test.u('b1'), test.d(0)), 'approved', '')$$, 'assigned CHRO');
select test.err('21 Unassigned CHRO cannot approve HR', $$select public.decide_timesheet_day(test.u('a1'), public.org_today(), 'approved', '')$$, 'assigned CHRO');
reset role; select test.login(test.u('f1')); set role authenticated;
select test.err('22 CEO cannot approve a Manager', $$select public.decide_leave(test.lv(test.u('b1'), test.d(0)), 'approved', '')$$, 'assigned CHRO');
select test.err('22 CEO cannot approve HR', $$select public.decide_timesheet_day(test.u('a1'), public.org_today(), 'approved', '')$$, 'assigned CHRO');
select test.err('23 CEO cannot approve an Employee', $$select public.decide_leave(test.lv(test.u('e1'), test.d(0)), 'approved', '')$$, 'assigned Manager');
select test.err('23 CEO cannot approve a Team Leader', $$select public.decide_leave(test.lv(test.u('d1'), test.d(0)), 'approved', '')$$, 'assigned Manager');
select test.err('23 CEO cannot approve a Project Manager', $$select public.decide_timesheet_day(test.u('d2'), public.org_today(), 'approved', '')$$, 'assigned Manager');
reset role; select test.login(test.u('f2')); set role authenticated;
select test.err('24 Unassigned CEO cannot approve a CHRO', $$select public.decide_leave(test.lv(test.u('c1'), test.d(0)), 'approved', '')$$, 'assigned CEO');
select test.err('24 Unassigned CEO cannot approve a CHRO timesheet', $$select public.decide_timesheet_day(test.u('c1'), public.org_today(), 'approved', '')$$, 'assigned CEO');

-- ===================================================================== 1–12 + 38–40  SUCCESSFUL WORKFLOWS
reset role; select test.login(test.u('b1')); set role authenticated;
select test.err('39 Requesting changes needs a note',
  $$select public.decide_leave(test.lv(test.u('e1'), test.d(0)), 'changes', '')$$, 'note');
select test.noerr('39 Manager requests changes on Employee leave',
  $$select public.decide_leave(test.lv(test.u('e1'), test.d(0)), 'changes', 'Please move it a week')$$);
reset role; select test.login(test.u('e1')); set role authenticated;
select test.noerr('40 Employee corrects and resubmits the leave',
  $$update public.leave_requests set start_date = test.d(1), end_date = test.d(1), status = 'pending'
    where id = test.lv(auth.uid(), test.d(0))$$);
select test.ok('40 Resubmission follows the hierarchy (Manager) and keeps history',
  test.route_of(test.lv(auth.uid(), test.d(1))) = 'manager'
  and exists (select 1 from public.leave_history where leave_id = test.lv(auth.uid(), test.d(1)) and action = 'Resubmitted'));
reset role;
select test.ok('40 Resubmission notified the assigned Manager',
  test.notif(test.u('b1'), 'Emma Emp08 (Employee) resubmitted a request for%') = 1);
select test.login(test.u('b1')); set role authenticated;
select test.noerr('1 Employee leave approved by assigned Manager', $$select public.decide_leave(test.lv(test.u('e1'), test.d(1)), 'approved', '')$$);
select test.err('Duplicate decision is refused', $$select public.decide_leave(test.lv(test.u('e1'), test.d(1)), 'rejected', 'x')$$, 'no longer pending');
select test.noerr('2 Employee timesheet approved by assigned Manager', $$select public.decide_timesheet_day(test.u('e1'), public.org_today(), 'approved', '')$$);
select test.noerr('3 Team Leader leave approved by assigned Manager', $$select public.decide_leave(test.lv(test.u('d1'), test.d(0)), 'approved', '')$$);
select test.noerr('4 Team Leader timesheet approved by assigned Manager', $$select public.decide_timesheet_day(test.u('d1'), public.org_today(), 'approved', 'Good')$$);
select test.err('38 Rejecting needs a note', $$select public.decide_leave(test.lv(test.u('d1'), test.d(2)), 'rejected', '')$$, 'note');
select test.noerr('38 Manager rejects a request', $$select public.decide_leave(test.lv(test.u('d1'), test.d(2)), 'rejected', 'Team is short that week')$$);
select test.noerr('5 Project Manager leave approved by assigned Manager', $$select public.decide_leave(test.lv(test.u('d2'), test.d(0)), 'approved', '')$$);
select test.noerr('39 Manager requests changes on the PM timesheet', $$select public.decide_timesheet_day(test.u('d2'), public.org_today(), 'changes', 'Add detail')$$);
reset role; select test.login(test.u('d2')); set role authenticated;
select test.noerr('40 PM corrects the timesheet', $$update public.time_entries set description = 'More detail' where user_id = auth.uid() and work_date = public.org_today()$$);
select test.noerr('40 PM resubmits the timesheet', $$select public.submit_timesheet_day(null)$$);
select test.ok('40 Timesheet resubmission follows the hierarchy',
  (select approval_route = 'manager' and resubmissions = 1 and status = 'submitted' from public.daily_timesheets where user_id = auth.uid() and work_date = public.org_today()));
reset role; select test.login(test.u('b1')); set role authenticated;
select test.noerr('6 Project Manager timesheet approved by assigned Manager', $$select public.decide_timesheet_day(test.u('d2'), public.org_today(), 'approved', '')$$);
reset role; select test.login(test.u('c1')); set role authenticated;
select test.noerr('7 Manager leave approved by assigned CHRO', $$select public.decide_leave(test.lv(test.u('b1'), test.d(0)), 'approved', '')$$);
select test.noerr('8 Manager timesheet approved by assigned CHRO', $$select public.decide_timesheet_day(test.u('b1'), public.org_today(), 'approved', '')$$);
select test.noerr('9 HR leave approved by assigned CHRO', $$select public.decide_leave(test.lv(test.u('a1'), test.d(0)), 'approved', '')$$);
select test.noerr('10 HR timesheet approved by assigned CHRO', $$select public.decide_timesheet_day(test.u('a1'), public.org_today(), 'approved', '')$$);
reset role; select test.login(test.u('f1')); set role authenticated;
select test.noerr('11 CHRO leave approved by assigned CEO', $$select public.decide_leave(test.lv(test.u('c1'), test.d(0)), 'approved', '')$$);
select test.noerr('12 CHRO timesheet approved by assigned CEO', $$select public.decide_timesheet_day(test.u('c1'), public.org_today(), 'approved', '')$$);
reset role;
select test.ok('Decision history records approver and role', exists (
  select 1 from public.leave_history where leave_id = test.lv(test.u('c1'), test.d(0))
    and action = 'Approved' and actor_id = test.u('f1') and actor_role = 'ceo'));
select test.ok('43 Requester notified of the decision (with approver level)',
  test.notif(test.u('c1'), 'Cyd CEO08 (CEO) approved your unpaid leave%') = 1
  and test.notif(test.u('d1'), 'Mark Mgr08 (Manager) rejected your unpaid leave%') = 1
  and test.notif(test.u('e1'), 'Mark Mgr08 (Manager) requested changes on%') = 1);
select test.ok('44 Counts drop to zero once decided',
  (select count(*) from public.leave_requests where status = 'pending' and user_id in (test.u('d1'), test.u('d2'), test.u('b1'), test.u('a1'), test.u('c1'))) = 0);

-- ===================================================================== 49  LEAVE-TIME SYNC
select test.ok('49 Approved leave created absence records', (select count(*) from public.leave_time_records
  where leave_request_id = test.lv(test.u('e1'), test.d(1)) and status = 'active') = 1);

-- ===================================================================== 41  APPROVED-LEAVE CANCELLATION
select test.login(test.u('e1')); set role authenticated;
select test.noerr('41 Employee asks to cancel approved leave',
  $$select public.request_leave_cancellation(test.lv(auth.uid(), test.d(1)), 'Plans changed')$$);
reset role;
select test.ok('41 Cancellation routed and notified to the assigned Manager only',
  (select approval_route from public.leave_cancellation_requests where leave_request_id = test.lv(test.u('e1'), test.d(1))) = 'manager'
  and test.notif(test.u('b1'), 'Emma Emp08 asked to cancel%') = 1
  and (select count(*) from public.notifications where text like 'Emma Emp08 asked to cancel%') = 1);
select test.login(test.u('a1')); set role authenticated;
select test.err('41 HR cannot decide the cancellation',
  $$select public.decide_leave_cancellation((select id from public.leave_cancellation_requests where leave_request_id = test.lv(test.u('e1'), test.d(1))), 'approved', '')$$, 'assigned Manager');
reset role; select test.login(test.u('c1')); set role authenticated;
select test.err('41 CHRO cannot decide an Employee cancellation',
  $$select public.decide_leave_cancellation((select id from public.leave_cancellation_requests where leave_request_id = test.lv(test.u('e1'), test.d(1))), 'approved', '')$$, 'assigned Manager');
reset role; select test.login(test.u('b1')); set role authenticated;
select test.noerr('41 Assigned Manager approves the cancellation',
  $$select public.decide_leave_cancellation((select id from public.leave_cancellation_requests where leave_request_id = test.lv(test.u('e1'), test.d(1))), 'approved', '')$$);
select test.ok('49 Cancellation revoked the absence records and cancelled the leave',
  (select status from public.leave_requests where id = test.lv(test.u('e1'), test.d(1))) = 'cancelled'
  and not exists (select 1 from public.leave_time_records where leave_request_id = test.lv(test.u('e1'), test.d(1)) and status = 'active'));
select test.noerr('41 Manager asks to cancel own approved leave',
  $$select public.request_leave_cancellation(test.lv(auth.uid(), test.d(0)), 'No longer needed')$$);
reset role; select test.login(test.u('f1')); set role authenticated;
select test.err('41 CEO cannot decide a Manager cancellation',
  $$select public.decide_leave_cancellation((select id from public.leave_cancellation_requests where leave_request_id = test.lv(test.u('b1'), test.d(0))), 'approved', '')$$, 'assigned CHRO');
reset role; select test.login(test.u('c1')); set role authenticated;
select test.ok('44 CHRO cancellation count', (select cancellation_pending from public.approval_counts()) = 1);
select test.noerr('41 Assigned CHRO decides the Manager cancellation',
  $$select public.decide_leave_cancellation((select id from public.leave_cancellation_requests where leave_request_id = test.lv(test.u('b1'), test.d(0))), 'rejected', 'Needed for planning')$$);

-- ===================================================================== 42  CONFLICT RESOLUTION
reset role; select test.login(test.u('e1')); set role authenticated;
select test.noerr('42 Employee requests leave for a day with logged work',
  $$select test.req_leave(public.org_today())$$);
reset role; select test.login(test.u('b1')); set role authenticated;
select test.noerr('42 Manager approves it (conflict detected)', $$select public.decide_leave(test.lv(test.u('e1'), public.org_today()), 'approved', '')$$);
reset role;
select test.ok('42 Conflict recorded and assigned Manager notified',
  exists (select 1 from public.time_leave_conflicts where user_id = test.u('e1') and status = 'open')
  and test.notif(test.u('b1'), 'Emma Emp08 has 1 day(s) where approved leave overlaps%') = 1
  and test.notif(test.u('a1'), 'Emma Emp08 has%') = 0);
select test.login(test.u('a1')); set role authenticated;
select test.err('42 HR cannot resolve the conflict',
  $$select public.resolve_time_leave_conflict((select id from public.time_leave_conflicts where user_id = test.u('e1') and status = 'open'), 'accepted', 'ok')$$, 'assigned approver');
reset role; select test.login(test.u('c1')); set role authenticated;
select test.err('42 CHRO cannot resolve an Employee conflict',
  $$select public.resolve_time_leave_conflict((select id from public.time_leave_conflicts where user_id = test.u('e1') and status = 'open'), 'accepted', 'ok')$$, 'assigned approver');
reset role; select test.login(test.u('e1')); set role authenticated;
select test.err('42 The employee cannot resolve their own conflict',
  $$select public.resolve_time_leave_conflict((select id from public.time_leave_conflicts where user_id = auth.uid() and status = 'open'), 'accepted', 'ok')$$, 'own');
reset role; select test.login(test.u('b1')); set role authenticated;
select test.ok('44 Manager conflict count', (select conflict_pending from public.approval_counts()) = 1);
select test.noerr('42 Assigned Manager resolves the conflict',
  $$select public.resolve_time_leave_conflict((select id from public.time_leave_conflicts where user_id = test.u('e1') and status = 'open'), 'accepted', 'Worked the morning by agreement')$$);

-- ===================================================================== 25  INACTIVE APPROVER
reset role; select test.logout();
select test.noerr('25 Operator deactivates Manager3', $$update public.profiles set active = false where id = test.u('b3')$$);
select test.ok('25 The orphaned request is reported for correction',
  exists (select 1 from public.approval_routing_issues() where issue = 'pending_without_approver' and profile_id = test.u('e3')));
select test.err('27 An inactive person cannot be assigned as approver',
  $$select public.operator_set_role(test.u('e4'), 'employee', test.u('b3'))$$, 'inactive');
select test.login(test.u('b3')); set role authenticated;
select test.err('25 Inactive approver cannot approve',
  $$select public.decide_leave(test.lv(test.u('e3'), test.d(0)), 'approved', '')$$, 'not allowed');

-- ===================================================================== REASSIGNMENT RECONCILIATION
reset role; select test.login(test.u('a1')); set role authenticated;
select test.noerr('HR reassigns Employee2 from Manager2 to Manager', $$update public.profiles set manager_id = test.u('b1') where id = test.u('e2')$$);
reset role; select test.login(test.u('b2')); set role authenticated;
select test.err('The former approver can no longer decide',
  $$select public.decide_leave(test.lv(test.u('e2'), test.d(0)), 'approved', '')$$, 'assigned Manager');
reset role;
select test.ok('The new approver was notified of the waiting request',
  test.notif(test.u('b1'), '1 pending request(s) from Eli Emp08b now await your approval.') = 1);
select test.login(test.u('b1')); set role authenticated;
select test.noerr('The new approver decides', $$select public.decide_leave(test.lv(test.u('e2'), test.d(0)), 'approved', '')$$);

reset role; select test.login(test.u('f1')); set role authenticated;
select test.noerr('CEO promotes an Employee with a pending request to Manager', $$update public.profiles set role = 'manager' where id = test.u('e5')$$);
select test.ok('Promotion clears the now-invalid approver and re-routes the request to CHRO',
  (select manager_id is null from public.profiles where id = test.u('e5'))
  and test.route_of(test.lv(test.u('e5'), test.d(0))) = 'chro');
reset role; select test.login(test.u('b1')); set role authenticated;
select test.err('The former Manager can no longer decide the promoted person''s request',
  $$select public.decide_leave(test.lv(test.u('e5'), test.d(0)), 'approved', '')$$, 'assigned CHRO');
reset role; select test.login(test.u('a1')); set role authenticated;
select test.ok('The request without an approver is reported',
  exists (select 1 from public.approval_routing_issues() where issue = 'pending_without_approver' and profile_id = test.u('e5')));
select test.err('HR cannot assign a Manager to a Manager',
  $$update public.profiles set manager_id = test.u('b1') where id = test.u('e5')$$, 'active CHRO');
select test.noerr('HR assigns the CHRO', $$update public.profiles set manager_id = test.u('c1') where id = test.u('e5')$$);
reset role; select test.login(test.u('c1')); set role authenticated;
select test.noerr('The assigned CHRO decides it', $$select public.decide_leave(test.lv(test.u('e5'), test.d(0)), 'approved', '')$$);

-- ===================================================================== 30  UNAUTHORISED CHANGES
reset role; select test.login(test.u('a1')); set role authenticated;
select test.err('30 HR cannot change roles', $$update public.profiles set role = 'manager' where id = test.u('e4')$$, 'Only the CEO');
select test.err('30 HR cannot change their own approver', $$update public.profiles set manager_id = null where id = auth.uid()$$, 'only change your name');
select test.err('30 HR cannot change a CHRO account', $$update public.profiles set active = false where id = test.u('c2')$$, 'HR cannot change CHRO');
reset role; select test.login(test.u('c1')); set role authenticated;
select test.err('30 CHRO cannot promote anyone to CEO', $$update public.profiles set role = 'ceo' where id = test.u('e4')$$, 'Only the CEO');
select test.err('30 CHRO cannot promote themselves', $$update public.profiles set role = 'ceo' where id = auth.uid()$$, 'only change your name');
select test.err('30 CHRO cannot change a CEO account', $$update public.profiles set active = false where id = test.u('f2')$$, 'CEO accounts');
reset role; select test.login(test.u('f1')); set role authenticated;
select test.err('30 Even the CEO cannot grant CEO access', $$update public.profiles set role = 'ceo' where id = test.u('e4')$$, 'trusted database operator');
select test.err('30 The CEO cannot demote another CEO', $$update public.profiles set role = 'manager' where id = test.u('f2')$$, 'trusted database operator');
select test.noerr('30 The CEO can assign a non-CEO role', $$update public.profiles set role = 'leader' where id = test.u('e4')$$);
select test.ok('30 Role assigned', (select role from public.profiles where id = test.u('e4')) = 'leader');
reset role; select test.login(test.u('b1')); set role authenticated;
select test.err('30 A Manager cannot change their own approver', $$update public.profiles set manager_id = test.u('c2') where id = auth.uid()$$, 'only change your name');
update public.profiles set manager_id = test.u('b1') where id = test.u('e4');
select test.ok('30 A Manager cannot reassign other people (RLS)', (select manager_id is null from public.profiles where id = test.u('e4')));
reset role; select test.login(test.u('e1')); set role authenticated;
select test.err('30 An Employee cannot change their own role', $$update public.profiles set role = 'manager' where id = auth.uid()$$, 'only change your name');
reset role; select test.logout();
select test.noerr('Operator retires the spare test CEOs', $$update public.profiles set active = false where id in (test.u('f2'), test.u('f9'))$$);
select test.err('30 The last active CEO cannot be removed (deactivating every CEO fails)',
  $$update public.profiles set active = false where role = 'ceo'$$, 'At least one active CEO');
select test.ok('30 Both remaining CEOs are still active',
  (select count(*) from public.profiles where role = 'ceo' and active) = 2);

-- ===================================================================== 45  EXISTING PENDING REQUESTS MIGRATED
select test.ok('45 No actionable request carries the retired HR route',
  not exists (select 1 from public.leave_requests where status = 'pending' and approval_route = 'hr')
  and not exists (select 1 from public.daily_timesheets where status = 'submitted' and approval_route = 'hr')
  and not exists (select 1 from public.leave_cancellation_requests where status = 'pending' and approval_route = 'hr'));
select test.err('45 The retired HR route cannot be written on an active request',
  $$update public.daily_timesheets set approval_route = 'hr' where id = '80000000-0000-0000-0000-0000000000d1'$$, 'daily_timesheets_route_chk');
select test.ok('45 PM request formerly with HR now goes to the assigned Manager',
  test.route_of('80000000-0000-0000-0000-000000000001') = 'manager');
select test.ok('45 Manager request formerly with HR now goes to the assigned CHRO',
  test.route_of('80000000-0000-0000-0000-000000000002') = 'chro');
select test.ok('45 HR request formerly with a line manager now goes to the CHRO',
  test.route_of('80000000-0000-0000-0000-000000000003') = 'chro');
select test.ok('45 Migrated timesheet and cancellation follow the new hierarchy',
  (select approval_route from public.daily_timesheets where id = '80000000-0000-0000-0000-0000000000d1') = 'manager'
  and (select approval_route from public.leave_cancellation_requests where id = '80000000-0000-0000-0000-0000000000c5') = 'manager');
select test.ok('45 Request IDs, content and submission time preserved',
  (select count(*) from test.pre0008_pending p
     left join public.leave_requests l on l.id = p.id
     left join public.daily_timesheets s on s.id = p.id
     left join public.leave_cancellation_requests c on c.id = p.id
    where coalesce(l.id, s.id, c.id) is null) = 0);
select test.ok('45 New approvers were told once', test.notif('00000000-0000-0000-0000-0000000000c1', '% were moved to you under the new approval hierarchy.') = 1
  and test.notif('00000000-0000-0000-0000-00000000000a', '% were moved to you under the new approval hierarchy.') = 1);
select test.ok('45 Routing migration is in the audit log',
  (select count(*) from public.audit_logs where action = 'Approval routing migrated') >= 6);
select test.ok('45 Requests without a valid approver are flagged (not auto-decided)',
  exists (select 1 from public.audit_logs where action = 'Pending request needs an approver' and detail like '%Pia PM%')
  and (select status from public.leave_requests where id = '80000000-0000-0000-0000-000000000004') = 'pending');
select test.ok('45 A pending request of someone who became CEO is kept for operator review',
  exists (select 1 from public.approval_routing_issues() where profile_id = '00000000-0000-0000-0000-0000000000b1' and detail like '%needs operator review%'));
select test.login('00000000-0000-0000-0000-0000000000c1'); set role authenticated;
select test.noerr('45 Assigned Manager decides the migrated PM request', $$select public.decide_leave('80000000-0000-0000-0000-000000000001', 'approved', '')$$);
select test.noerr('45 Assigned Manager decides the migrated cancellation', $$select public.decide_leave_cancellation('80000000-0000-0000-0000-0000000000c5', 'approved', '')$$);
select test.err('45 Nobody may decide the request without a valid approver',
  $$select public.decide_leave('80000000-0000-0000-0000-000000000004', 'approved', '')$$, 'assigned Manager');
select test.noerr('45 A changes-requested legacy request is resubmitted',
  $$update public.leave_requests set status = 'pending', reason = 'Adjusted' where id = '80000000-0000-0000-0000-000000000006'$$);
select test.ok('45 The resubmission uses the new hierarchy (CHRO)', test.route_of('80000000-0000-0000-0000-000000000006') = 'chro');
reset role; select test.login('00000000-0000-0000-0000-00000000000a'); set role authenticated;
select test.noerr('45 Migrated former Admin (now CHRO) decides the Manager request', $$select public.decide_leave('80000000-0000-0000-0000-000000000002', 'approved', '')$$);
reset role; select test.login('00000000-0000-0000-0000-0000000000b1'); set role authenticated;
select test.err('45 Migrated former Leadership (now CEO) cannot decide a Project Manager',
  $$select public.decide_leave('80000000-0000-0000-0000-000000000004', 'approved', '')$$, 'assigned Manager');

-- ===================================================================== 46 / 52 / 53  PRESERVATION
reset role; select test.logout();
-- (80…05 was cancelled and 80…06 resubmitted by the 45 tests above, on purpose)
select test.ok('46 Finalised leave decisions unchanged',
  not exists (select f.id from test.pre0008_final_leave f join public.leave_requests l on l.id = f.id
              where f.id not in ('80000000-0000-0000-0000-000000000005', '80000000-0000-0000-0000-000000000006') and (f.status, f.decided_by, f.decided_at, f.decision_note, f.approval_route, f.submitted_at, f.days)
                    is distinct from (l.status::text, l.decided_by, l.decided_at, l.decision_note, l.approval_route, l.submitted_at, l.days))
  and (select count(*) from test.pre0008_final_leave) = (select count(*) from public.leave_requests where id in (select id from test.pre0008_final_leave)));
select test.ok('46 Finalised timesheet decisions unchanged',
  not exists (select f.id from test.pre0008_final_sheets f join public.daily_timesheets s on s.id = f.id
              where (f.status, f.reviewed_by, f.reviewed_at, f.review_note, f.approval_route, f.resubmissions)
                    is distinct from (s.status::text, s.reviewed_by, s.reviewed_at, s.review_note, s.approval_route, s.resubmissions)));
select test.ok('46 Historical HR route labels remain readable on finished records',
  exists (select 1 from public.leave_requests where approval_route = 'hr' and status <> 'pending'));
select test.ok('46 Every earlier leave history row is intact',
  not exists (select * from test.pre0008_leave_history except select * from public.leave_history));
select test.ok('46 Every earlier timesheet review row is intact',
  not exists (select * from test.pre0008_ts_reviews except select * from public.timesheet_reviews));
select test.ok('46 Decisions made under retired roles keep their original role in history',
  exists (select 1 from public.leave_history where actor_role = 'admin')
  and exists (select 1 from public.leave_history where actor_role = 'leadership'));
select test.ok('53 Every existing user and profile preserved (same IDs, names, emails)',
  not exists (select 1 from test.pre0008_profiles o left join public.profiles p on p.id = o.id
              where p.id is null or (o.email, o.full_name) is distinct from (p.email, p.full_name))
  and (select auth_users from test.pre0008_counts) <= (select count(*) from auth.users));
select test.ok('53 Notifications, audit, memberships, schedules, leave records preserved or grown',
  (select c.notifications <= (select count(*) from public.notifications)
      and c.audit <= (select count(*) from public.audit_logs)
      and c.members <= (select count(*) from public.project_members)
      and c.ltr <= (select count(*) from public.leave_time_records)
      and c.schedules <= (select count(*) from public.employee_work_schedules)
   from test.pre0008_counts c));
select test.ok('52 Legacy accounts mapped exactly as reviewed',
  (select role from public.profiles where id = '00000000-0000-0000-0000-0000000000b1') = 'ceo'
  and (select role from public.profiles where id = '00000000-0000-0000-0000-00000000000a') = 'chro'
  and (select role from public.profiles where id = '06000000-0000-0000-0000-00000000000a') = 'hr'
  and (select count(*) from public.role_migration_plan where applied_at is null) = 0);
select test.ok('52 No retired role remains on any profile',
  not exists (select 1 from public.profiles where role in ('leadership', 'admin')));
select test.ok('52 Reporting lines that are no longer valid are reported, not silently changed',
  (select manager_id from public.profiles where id = '00000000-0000-0000-0000-0000000000d1') = '00000000-0000-0000-0000-0000000000b1'
  and exists (select 1 from public.approval_routing_issues() where issue = 'no_approver' and profile_id = '00000000-0000-0000-0000-0000000000d1'));

-- ===================================================================== 47  PROJECTS
select test.login(test.u('d2')); set role authenticated;
select test.noerr('47 PM assigns a member to own project', $$select public.assign_project_member('08000000-0000-0000-0000-0000000001f1', test.u('e2'))$$);
select test.noerr('47 PM updates own project', $$update public.projects set planned_hours = 120 where id = '08000000-0000-0000-0000-0000000001f1'$$);
select test.noerr('47 PM creates a project they own', $$insert into public.projects(code, name, pm_id) values ('PRJ08B', 'Project 08b', auth.uid())$$);
reset role; select test.login(test.u('b1')); set role authenticated;
select test.err('47 A Manager cannot change project teams', $$select public.assign_project_member('08000000-0000-0000-0000-0000000001f1', test.u('e4'))$$, 'projects you manage');
reset role; select test.login(test.u('f1')); set role authenticated;
select test.err('47 The CEO cannot change project teams', $$select public.assign_project_member('08000000-0000-0000-0000-0000000001f1', test.u('e4'))$$, 'projects you manage');
select test.ok('47 The CEO reads all projects (executive reporting)', (select count(*) from public.projects) >= 4);
reset role; select test.login(test.u('a1')); set role authenticated;
select test.noerr('47 HR can still manage project teams', $$select public.unassign_project_member('08000000-0000-0000-0000-0000000001f1', test.u('e2'))$$);
reset role; select test.login(test.u('c1')); set role authenticated;
select test.err('47 Only PMs create projects', $$insert into public.projects(code, name, pm_id) values ('PRJ08C', 'x', auth.uid())$$, 'row-level security');
reset role; select test.login('00000000-0000-0000-0000-0000000000d2'); set role authenticated;
select test.ok('47 Existing PM keeps access to existing projects', (select count(*) from public.my_loggable_projects()) >= 1);

-- ===================================================================== 48  WORKING SCHEDULES
reset role; select test.login(test.u('a1')); set role authenticated;
select test.noerr('48 HR sets an employee schedule', $$select public.set_employee_schedule(test.u('e1'), test.d(10), '{1,2,3,4}', 540, 780, 840, 1020, 'Four days')$$);
select test.ok('48 Schedule engine uses it', public.employee_working_minutes(test.u('e1'), test.d(10)) = 420
  and public.employee_working_minutes(test.u('e1'), test.d(10) + 4) = 0);
reset role; select test.login(test.u('f1')); set role authenticated;
select test.err('48 The CEO cannot change schedules', $$select public.set_employee_schedule(test.u('e1'), test.d(11), '{1,2,3}', 540, 780, 840, 1020, '')$$, 'Only HR or the CHRO');
reset role; select test.login(test.u('b1')); set role authenticated;
select test.err('48 A Manager cannot change schedules', $$select public.set_employee_schedule(test.u('e1'), test.d(11), '{1,2,3}', 540, 780, 840, 1020, '')$$, 'Only HR or the CHRO');
reset role; select test.login(test.u('c1')); set role authenticated;
select test.noerr('48 CHRO clears the override', $$select public.clear_employee_schedule((select id from public.employee_work_schedules where user_id = test.u('e1') and effective_from = test.d(10)))$$);
select test.ok('48 Default schedule applies again', public.employee_working_minutes(test.u('e1'), test.d(10)) = 480);

-- ===================================================================== 50  ATOMIC LEAVE POLICIES
select test.noerr('50 CHRO saves all leave policies', $$select public.save_leave_policies(test.policy_fixture())$$);
select test.err('50 A duplicate type rolls the whole save back',
  $$select public.save_leave_policies((select jsonb_agg(p || jsonb_build_object('type', 'annual')) from jsonb_array_elements(test.policy_fixture()) p))$$,
  'one policy for each leave type');
reset role; select test.login(test.u('a1')); set role authenticated;
select test.noerr('50 HR saves all leave policies', $$select public.save_leave_policies(test.policy_fixture())$$);
reset role; select test.login(test.u('f1')); set role authenticated;
select test.err('50 The CEO cannot save leave policies', $$select public.save_leave_policies(test.policy_fixture())$$, 'Only HR or the CHRO');
reset role; select test.login(test.u('e1')); set role authenticated;
select test.err('50 An Employee cannot save leave policies', $$select public.save_leave_policies(test.policy_fixture())$$, 'Only HR or the CHRO');

-- ===================================================================== OPERATIONAL PERMISSIONS
reset role; select test.login(test.u('f1')); set role authenticated;
select test.ok('CEO reads the audit log', (select count(*) from public.audit_logs) > 0);
select test.noerr('CEO organisation overview', $$select public.org_overview(public.org_today() - 30, public.org_today())$$);
update public.org_settings set org_name = 'CEO edit' where id;
select test.ok('CEO cannot change organisation settings (CHRO does)', (select org_name from public.org_settings) <> 'CEO edit');
reset role; select test.login(test.u('c1')); set role authenticated;
select test.ok('CHRO cannot read the audit log (CEO only)', (select count(*) from public.audit_logs) = 0);
select test.noerr('CHRO saves organisation settings', $$update public.org_settings set org_name = 'Org 08' where id$$);
reset role; select test.login(test.u('a1')); set role authenticated;
select test.noerr('HR adds a holiday', $$insert into public.holidays(holiday_date, name) values (date '2027-12-24', 'Holiday 08')$$);
update public.org_settings set org_name = 'Hacked' where id;
select test.ok('HR cannot change organisation settings (RLS)', (select org_name from public.org_settings) = 'Org 08');
reset role; select test.login(test.u('e1')); set role authenticated;
select test.err('Employees cannot read the routing issues report', $$select * from public.approval_routing_issues()$$, 'not allowed');
select test.err('Employees cannot run operator provisioning', $$select public.operator_set_role(auth.uid(), 'ceo')$$, 'permission denied');
select test.err('Employees cannot read the legacy mapping table', $$select * from public.role_migration_plan$$, 'permission denied');

reset role;
\o
\echo ===== UPDATE 0008 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more update 0008 tests failed.';
  end if;
end $$;
