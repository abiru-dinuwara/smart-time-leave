-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0017: private calendar feed (leave in my calendar).
-- Runs on a database with every migration applied (0001 … 0017).
-- Uses its own accounts (prefix 1a…).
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
  select ('1a000000-0000-0000-0000-0000000000' || p)::uuid
$$;
grant execute on function test.h(text) to authenticated;

create temp table u17_org as select allowed_email_domain from public.org_settings where id;
update public.org_settings set allowed_email_domain = null where id;
create temp table u17_hol as select * from public.holidays where holiday_date between public.org_today() - 100 and public.org_today() + 500;
delete from public.holidays where holiday_date between public.org_today() - 100 and public.org_today() + 500;

insert into auth.users(id, email, raw_user_meta_data) values
 (test.h('c1'), 'chro@u17.test',  '{"full_name":"U17 CHRO"}'),
 (test.h('b1'), 'mgr@u17.test',   '{"full_name":"U17 Manager"}'),
 (test.h('e1'), 'emp1@u17.test',  '{"full_name":"U17 Employee One"}'),
 (test.h('e2'), 'emp2@u17.test',  '{"full_name":"U17 Employee Two"}');
select test.noerr('Setup: accounts for 0017',
  $$select public.operator_set_role(test.h('c1'), 'chro', null),
           public.operator_set_role(test.h('b1'), 'manager', test.h('c1')),
           public.operator_set_role(test.h('e1'), 'employee', test.h('b1')),
           public.operator_set_role(test.h('e2'), 'employee', test.h('b1'))$$);

-- fixtures written directly (the workflow triggers are not what is being tested here)
set session_replication_role = replica;
insert into public.leave_requests(user_id, type, start_date, end_date, half, days, reason, status) values
 (test.h('e1'), 'annual', public.org_today() + 10, public.org_today() + 12, 'none', 3, 'SECRET REASON e1 approved', 'approved'),
 (test.h('e1'), 'sick',   public.org_today() + 20, public.org_today() + 20, 'AM',   0.5, 'SECRET REASON e1 pending', 'pending'),
 (test.h('e1'), 'casual', public.org_today() + 30, public.org_today() + 30, 'none', 1, 'rejected one', 'rejected'),
 (test.h('e1'), 'annual', public.org_today() + 40, public.org_today() + 40, 'none', 1, 'cancelled one', 'cancelled'),
 (test.h('e1'), 'annual', public.org_today() + 900, public.org_today() + 900, 'none', 1, 'too far ahead', 'approved'),
 (test.h('e2'), 'annual', public.org_today() + 11, public.org_today() + 11, 'none', 1, 'SECRET REASON e2', 'approved');
set session_replication_role = origin;
insert into public.holidays(holiday_date, name) values (public.org_today() + 15, 'U17 Test Holiday');

-- a signed-in employee creates, reads, replaces and switches off their own link
select test.login(test.h('e1')); set role authenticated;
select test.ok('FEED employee creates a link (64 hex characters)', public.rotate_calendar_feed() ~ '^[0-9a-f]{64}$');
select test.ok('FEED employee reads their own token', (select count(*) from public.calendar_feeds) = 1);
select test.err('FEED nobody writes the table directly',
  $$update public.calendar_feeds set token = repeat('a', 64)$$, 'permission denied');
reset role; select test.logout();
create temp table u17_t1 as select token from public.calendar_feeds where user_id = test.h('e1');
grant select on u17_t1 to authenticated;

-- the feed shows only that person's leave (approved + pending) and holidays — no reasons, no others
create temp table u17_feed1 as select * from public.calendar_feed((select token from u17_t1));
select test.ok('FEED shows the approved leave', exists (select 1 from u17_feed1 where kind = 'leave' and title = 'Annual leave' and status = 'approved' and end_date - start_date = 2));
select test.ok('FEED shows the pending half-day leave', exists (select 1 from u17_feed1 where title = 'Sick leave' and status = 'pending' and half = 'AM'));
select test.ok('FEED shows the company holiday', exists (select 1 from u17_feed1 where kind = 'holiday' and title = 'U17 Test Holiday'));
select test.ok('FEED hides rejected and cancelled leave', not exists (select 1 from u17_feed1 where title in ('Casual leave')) and (select count(*) from u17_feed1 where kind = 'leave') = 2);
select test.ok('FEED hides leave far ahead', (select count(*) from u17_feed1 where start_date > public.org_today() + 500) = 0);
select test.ok('FEED shows nobody else''s leave', (select count(*) from u17_feed1 where kind = 'leave') = 2);
select test.ok('FEED exposes no reasons', (select count(*) from u17_feed1 where title ilike '%secret%' or title ilike '%reason%') = 0);
select test.ok('FEED needs no sign-in, but nobody signed out can create or switch off a link',
  has_function_privilege('anon', 'public.calendar_feed(text)', 'execute')
  and not has_function_privilege('anon', 'public.rotate_calendar_feed()', 'execute')
  and not has_function_privilege('anon', 'public.revoke_calendar_feed()', 'execute')
  and not has_table_privilege('anon', 'public.calendar_feeds', 'select'));

-- wrong or malformed tokens return nothing
select test.ok('FEED a wrong token returns nothing', (select count(*) from public.calendar_feed(repeat('0', 64))) = 0);
select test.ok('FEED a malformed token returns nothing', (select count(*) from public.calendar_feed('abc')) = 0 and (select count(*) from public.calendar_feed(null)) = 0);

-- a colleague cannot see the token; a new link replaces the old one
select test.login(test.h('e2')); set role authenticated;
select test.ok('FEED a colleague cannot read the token', (select count(*) from public.calendar_feeds) = 0);
reset role; select test.logout();
select test.login(test.h('e1')); set role authenticated;
select test.ok('FEED a new link is different', public.rotate_calendar_feed() <> (select token from u17_t1));
reset role; select test.logout();
select test.ok('FEED the old link stops working', (select count(*) from public.calendar_feed((select token from u17_t1))) = 0);
select test.ok('FEED the new link works', (select count(*) from public.calendar_feed((select token from public.calendar_feeds where user_id = test.h('e1')))) = 4);  -- ok marker + 2 leave + 1 holiday

-- a deactivated person's link stops; switching off removes the link
update public.profiles set active = false where id = test.h('e1');
select test.ok('FEED a deactivated account''s link returns nothing', (select count(*) from public.calendar_feed((select token from public.calendar_feeds where user_id = test.h('e1')))) = 0);
update public.profiles set active = true where id = test.h('e1');
select test.login(test.h('e1')); set role authenticated;
select test.noerr('FEED employee switches the link off', $$select public.revoke_calendar_feed()$$);
reset role; select test.logout();
select test.ok('FEED the link is gone', (select count(*) from public.calendar_feeds where user_id = test.h('e1')) = 0);

-- restore for any later suite
delete from public.holidays where name = 'U17 Test Holiday';
insert into public.holidays select * from u17_hol on conflict do nothing;
update public.org_settings o set allowed_email_domain = u.allowed_email_domain from u17_org u where o.id;

\o
\echo ===== UPDATE 0017 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more UPDATE 0017 tests failed.';
  end if;
end $$;
