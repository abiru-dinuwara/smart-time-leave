-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0014: profile privacy (SEC-01), read-only notifications,
-- working-day helpers follow the configured working week.
-- Runs on a database with every migration applied (0001 … 0014).
-- Uses its own accounts (prefix 0e…). Safe to run more than once.
-- =====================================================================
do $guard$
begin
  if to_regclass('test.results') is null
     or exists (select 1 from pg_roles where rolname in ('supabase_admin', 'supabase_auth_admin')) then
    raise exception 'Run this test only against the temporary local test database.';
  end if;
end $guard$;

\o /dev/null
truncate test.results;
select test.logout();
create or replace function test.h(p text) returns uuid language sql immutable as $$
  select ('0e000000-0000-0000-0000-0000000000' || p)::uuid
$$;
grant execute on function test.h(text) to authenticated;

create temp table u14_dom as select allowed_email_domain, work_days from public.org_settings where id;
update public.org_settings set allowed_email_domain = null where id;
insert into auth.users(id, email, raw_user_meta_data) values
 (test.h('f1'), 'ceo@u14.test',  '{"full_name":"U14 CEO"}'),
 (test.h('c1'), 'chro@u14.test', '{"full_name":"U14 CHRO"}'),
 (test.h('b1'), 'mgr@u14.test',  '{"full_name":"U14 Manager"}'),
 (test.h('d1'), 'pm@u14.test',   '{"full_name":"U14 PM"}'),
 (test.h('a7'), 'lead@u14.test', '{"full_name":"U14 Leader"}'),
 (test.h('e1'), 'emp@u14.test',  '{"full_name":"U14 Employee"}'),
 (test.h('e2'), 'emp2@u14.test', '{"full_name":"U14 Employee Two"}')
on conflict (id) do nothing;
select public.operator_set_role(test.h('f1'), 'ceo', null, 'u14');
select public.operator_set_role(test.h('c1'), 'chro', test.h('f1'), 'u14');
select public.operator_set_role(test.h('b1'), 'manager', test.h('c1'), 'u14');
select public.operator_set_role(test.h('d1'), 'pm', test.h('b1'), 'u14');
select public.operator_set_role(test.h('a7'), 'leader', test.h('b1'), 'u14');
select public.operator_set_role(test.h('e1'), 'employee', test.h('b1'), 'u14');
select public.operator_set_role(test.h('e2'), 'employee', test.h('b1'), 'u14');
update public.profiles set active = true, emp_no = 'U14-' || right(id::text, 2) where id::text like '0e000000-%';

-- 1. Profile privacy ---------------------------------------------------------
select test.login(test.h('e1')); set role authenticated;
select test.ok('SEC-01 Employee sees exactly self + approver', (select count(*) = 2 from public.profiles));
select test.ok('SEC-01 Employee sees own profile with e-mail', (select email = 'emp@u14.test' from public.profiles where id = test.h('e1')));
select test.ok('SEC-01 Employee sees their approver', exists (select 1 from public.profiles where id = test.h('b1')));
select test.ok('SEC-01 Employee cannot see a colleague', not exists (select 1 from public.profiles where id = test.h('e2')));
select test.ok('SEC-01 my_approver() still works', (select public.my_approver()::text like '%' || test.h('b1')::text || '%'));
select test.noerr('SEC-01 Employee can still request leave',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, half, reason, status)
    values (auth.uid(), 'unpaid', public.org_today() + 200, public.org_today() + 200, 'none', 'U14 privacy check', 'draft')$$);
reset role; select test.logout();

select test.login(test.h('a7')); set role authenticated;
select test.ok('SEC-01 Team Leader sees exactly self + approver', (select count(*) = 2 from public.profiles));
reset role; select test.logout();

select test.login(test.h('d1')); set role authenticated;
select test.ok('SEC-01 Project Manager keeps the directory', exists (select 1 from public.profiles where id = test.h('e2')));
reset role; select test.logout();
select test.login(test.h('b1')); set role authenticated;
select test.ok('SEC-01 Manager keeps the directory', exists (select 1 from public.profiles where id = test.h('e2')));
reset role; select test.logout();

update public.profiles set active = false where id = test.h('e2');
select test.login(test.h('e2')); set role authenticated;
select test.ok('SEC-01 Deactivated account still reads its own row', exists (select 1 from public.profiles where id = test.h('e2') and not active));
select test.ok('SEC-01 Deactivated account reads nobody else', (select count(*) = 1 from public.profiles));
reset role; select test.logout();
update public.profiles set active = true where id = test.h('e2');

-- 2. Notifications -----------------------------------------------------------
insert into public.notifications(user_id, type, text, link) values (test.h('e1'), 'u14', 'Your leave was rejected', '/leave');
select test.login(test.h('e1')); set role authenticated;
select test.noerr('NOTIF Employee can mark a notification read',
  $$update public.notifications set read = true where user_id = auth.uid() and type = 'u14'$$);
select test.err('NOTIF Employee cannot rewrite notification text',
  $$update public.notifications set text = 'Your leave was approved' where user_id = auth.uid() and type = 'u14'$$, 'permission denied');
select test.err('NOTIF Employee cannot rewrite notification link',
  $$update public.notifications set link = 'https://example.com' where user_id = auth.uid() and type = 'u14'$$, 'permission denied');
reset role; select test.logout();
select test.ok('NOTIF Text unchanged', exists (select 1 from public.notifications where user_id = test.h('e1') and type = 'u14' and text = 'Your leave was rejected' and read));

-- 3. Working-day helpers -----------------------------------------------------
update public.org_settings set work_days = '{1,2,3,4,5,6,7}' where id;
select test.ok('WD working_days() follows a 7-day week',
  public.working_days('2031-03-03', '2031-03-09') = 7 - (select count(*) from public.holidays where holiday_date between '2031-03-03' and '2031-03-09'));
select test.ok('WD is_working_day() is true on a Sunday in a 7-day week',
  public.is_working_day('2031-03-09') or exists (select 1 from public.holidays where holiday_date = '2031-03-09'));
update public.org_settings set work_days = '{1,2,3,4,5}' where id;
select test.ok('WD working_days() follows Mon-Fri again',
  public.working_days('2031-03-03', '2031-03-09') = 5 - (select count(*) from public.holidays where holiday_date between '2031-03-03' and '2031-03-07'));
select test.ok('WD is_working_day() false on Sunday in Mon-Fri', not public.is_working_day('2031-03-09'));

update public.org_settings set allowed_email_domain = (select allowed_email_domain from u14_dom), work_days = (select work_days from u14_dom) where id;

\o
\echo ===== UPDATE 0014 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more UPDATE 0014 tests failed.';
  end if;
end $$;
