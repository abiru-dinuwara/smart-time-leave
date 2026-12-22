-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0016: private calendar address (meeting suggestions).
-- Runs on a database with every migration applied (0001 … 0016).
-- Uses its own accounts (prefix 0c…).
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
  select ('0c000000-0000-0000-0000-0000000000' || p)::uuid
$$;
grant execute on function test.h(text) to authenticated;

create temp table u16_org as select allowed_email_domain from public.org_settings where id;
update public.org_settings set allowed_email_domain = null where id;

insert into auth.users(id, email, raw_user_meta_data) values
 (test.h('c1'), 'chro@u16.test',  '{"full_name":"U16 CHRO"}'),
 (test.h('b1'), 'mgr@u16.test',   '{"full_name":"U16 Manager"}'),
 (test.h('e1'), 'emp1@u16.test',  '{"full_name":"U16 Employee One"}'),
 (test.h('e2'), 'emp2@u16.test',  '{"full_name":"U16 Employee Two"}'),
 (test.h('9a'), 'admin@u16.test', '{"full_name":"U16 Admin"}');
select test.noerr('Setup: accounts for 0016',
  $$select public.operator_set_role(test.h('c1'), 'chro', null),
           public.operator_set_role(test.h('b1'), 'manager', test.h('c1')),
           public.operator_set_role(test.h('e1'), 'employee', test.h('b1')),
           public.operator_set_role(test.h('e2'), 'employee', test.h('b1')),
           public.operator_set_role(test.h('9a'), 'admin', null)$$);

-- an employee saves, reads, changes and removes their own address
select test.login(test.h('e1')); set role authenticated;
select test.noerr('CAL employee saves their own calendar address',
  $$insert into public.calendar_links(user_id, ics_url) values (test.h('e1'), 'https://calendar.example.com/private-abc/basic.ics')$$);
select test.ok('CAL employee reads it back', (select ics_url from public.calendar_links where user_id = test.h('e1')) = 'https://calendar.example.com/private-abc/basic.ics');
select test.noerr('CAL employee replaces it', $$update public.calendar_links set ics_url = 'https://calendar.example.com/private-def/basic.ics', updated_at = now() where user_id = test.h('e1')$$);
select test.err('CAL a second row for the same person is refused',
  $$insert into public.calendar_links(user_id, ics_url) values (test.h('e1'), 'https://calendar.example.com/x.ics')$$, 'duplicate key');
select test.err('CAL an address that is not https is refused',
  $$update public.calendar_links set ics_url = 'http://calendar.example.com/x.ics' where user_id = test.h('e1')$$, 'calendar_links_url_chk');
select test.err('CAL nobody can save an address for someone else',
  $$insert into public.calendar_links(user_id, ics_url) values (test.h('e2'), 'https://calendar.example.com/other.ics')$$, 'row-level security');
reset role; select test.logout();

-- nobody else can read or change it: manager, CHRO, admin, colleague
select test.login(test.h('e2')); set role authenticated;
select test.ok('CAL a colleague cannot see it', (select count(*) from public.calendar_links) = 0);
update public.calendar_links set ics_url = 'https://evil.example.com/a.ics';
delete from public.calendar_links;
reset role; select test.logout();
select test.ok('CAL a colleague could not change or delete it',
  (select ics_url from public.calendar_links where user_id = test.h('e1')) = 'https://calendar.example.com/private-def/basic.ics');
select test.login(test.h('b1')); set role authenticated;
select test.ok('CAL the approving manager cannot see it', (select count(*) from public.calendar_links) = 0);
reset role; select test.logout();
select test.login(test.h('c1')); set role authenticated;
select test.ok('CAL the CHRO cannot see it', (select count(*) from public.calendar_links) = 0);
reset role; select test.logout();
select test.login(test.h('9a')); set role authenticated;
select test.ok('CAL the System Administrator cannot see it', (select count(*) from public.calendar_links) = 0);
reset role; select test.logout();

-- signed-out access
select test.ok('CAL signed-out visitors have no access',
  not has_table_privilege('anon', 'public.calendar_links', 'select') and not has_table_privilege('anon', 'public.calendar_links', 'insert'));

-- the owner can remove it; deleting an account removes the address too
select test.login(test.h('e1')); set role authenticated;
delete from public.calendar_links where user_id = test.h('e1');
select test.ok('CAL owner removes it', (select count(*) from public.calendar_links where user_id = test.h('e1')) = 0);
select test.noerr('CAL owner saves it again', $$insert into public.calendar_links(user_id, ics_url) values (test.h('e1'), 'https://calendar.example.com/again.ics')$$);
reset role; select test.logout();
select test.ok('CAL the address is stored for the owner only', (select count(*) from public.calendar_links) = 1);
delete from auth.users where id = test.h('e1');
select test.ok('CAL deleting the account removes the address', (select count(*) from public.calendar_links) = 0);

update public.org_settings o set allowed_email_domain = u.allowed_email_domain from u16_org u where o.id;

\o
\echo ===== UPDATE 0016 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more UPDATE 0016 tests failed.';
  end if;
end $$;
