-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0019: Google Calendar connections (credential storage, isolation, OAuth transactions)
-- and timesheet suggestions (import, duplicate prevention, accept / dismiss, overlaps, leave,
-- permissions, disconnect).
-- Runs on a database with every migration applied (0001 … 0019).
-- Uses its own accounts (prefix 0e…). Restores the settings it changes.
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

create temp table u19_org as select allowed_email_domain from public.org_settings where id;
update public.org_settings set allowed_email_domain = null where id;

insert into auth.users(id, email, raw_user_meta_data) values
 (test.h('f1'), 'ceo@u19.test',  '{"full_name":"U19 CEO"}'),
 (test.h('c1'), 'chro@u19.test', '{"full_name":"U19 CHRO"}'),
 (test.h('c2'), 'hr@u19.test',   '{"full_name":"U19 HR"}'),
 (test.h('b1'), 'mgr@u19.test',  '{"full_name":"U19 Manager"}'),
 (test.h('d1'), 'pm1@u19.test',  '{"full_name":"U19 PM One"}'),
 (test.h('a1'), 'adm@u19.test',  '{"full_name":"U19 Admin"}'),
 (test.h('e1'), 'emp1@u19.test', '{"full_name":"U19 Employee One"}'),
 (test.h('e2'), 'emp2@u19.test', '{"full_name":"U19 Employee Two"}'),
 (test.h('e3'), 'emp3@u19.test', '{"full_name":"U19 Employee Three"}'),
 (test.h('e4'), 'emp4@u19.test', '{"full_name":"U19 Employee Four"}')
on conflict (id) do nothing;
select public.operator_set_role(test.h('f1'), 'ceo', null, 'u19');
select public.operator_set_role(test.h('c1'), 'chro', test.h('f1'), 'u19');
select public.operator_set_role(test.h('c2'), 'hr', test.h('c1'), 'u19');
select public.operator_set_role(test.h('b1'), 'manager', test.h('c1'), 'u19');
select public.operator_set_role(test.h('d1'), 'pm', test.h('b1'), 'u19');
select public.operator_set_role(test.h('a1'), 'admin', null, 'u19');
select public.operator_set_role(test.h('e1'), 'employee', test.h('b1'), 'u19');
select public.operator_set_role(test.h('e2'), 'employee', test.h('b1'), 'u19');
select public.operator_set_role(test.h('e3'), 'employee', test.h('b1'), 'u19');
select public.operator_set_role(test.h('e4'), 'employee', test.h('b1'), 'u19');
update public.profiles set active = true, emp_no = 'U19-' || right(id::text, 2) where id::text like '0e000000-%';

-- helpers (definer functions so the test can look rows up whatever role it runs as)
create or replace function test.pid(c text) returns uuid language sql stable security definer as $$ select id from public.projects where code = c $$;
create or replace function test.sid(p_user uuid, ext text) returns uuid language sql stable security definer as $$
  select id from public.timesheet_suggestions where user_id = p_user and external_event_id = ext order by created_at limit 1 $$;
create or replace function test.sstat(p_user uuid, ext text) returns text language sql stable security definer as $$
  select status from public.timesheet_suggestions where user_id = p_user and external_event_id = ext order by created_at limit 1 $$;
create or replace function test.nsug(p_user uuid) returns int language sql stable security definer as $$
  select count(*)::int from public.timesheet_suggestions where user_id = p_user $$;
create or replace function test.nent(p_user uuid) returns int language sql stable security definer as $$
  select count(*)::int from public.time_entries where user_id = p_user and work_date = public.org_today() $$;
create or replace function test.item(ext text, title text, proj uuid, st text, en text, cands uuid[] default '{}') returns jsonb language sql immutable as $$
  select jsonb_build_object('external_id', ext, 'title', title, 'project_id', proj, 'candidates', to_jsonb(cands), 'task', title,
                            'description', 'Meeting: ' || title, 'start_time', st, 'end_time', en, 'response', 'accepted') $$;
create or replace function test.svc() returns void language sql as $$ select 1 $$;
grant execute on all functions in schema test to authenticated, service_role;
grant usage on schema test to service_role;
grant insert, select on test.results to service_role;
grant usage on sequence test.results_n_seq to service_role;

-- ----- projects: e1 works on U19A; e2 only on U19B ---------------------------
select test.login(test.h('d1')); set role authenticated;
insert into public.projects(code, name, pm_id) values ('U19A', 'U19 Alpha', auth.uid());
insert into public.projects(code, name, pm_id) values ('U19B', 'U19 Beta', auth.uid());
select public.assign_project_member(test.pid('U19A'), test.h('e1'));
select public.assign_project_member(test.pid('U19A'), test.h('e3'));
select public.assign_project_member(test.pid('U19A'), test.h('e4'));
select public.assign_project_member(test.pid('U19B'), test.h('e2'));
reset role; select test.logout();

-- =====================================================================
-- A. Who can touch what
-- =====================================================================
select test.ok('PRIV the four new tables have row-level security',
  (select count(*) from pg_class where oid in ('public.calendar_connections'::regclass, 'public.calendar_connection_secrets'::regclass,
     'public.calendar_oauth_transactions'::regclass, 'public.timesheet_suggestions'::regclass) and relrowsecurity) = 4);
select test.ok('PRIV signed-out visitors have no access to any of them',
  not (has_table_privilege('anon', 'public.calendar_connections', 'select') or has_table_privilege('anon', 'public.calendar_connection_secrets', 'select')
    or has_table_privilege('anon', 'public.calendar_oauth_transactions', 'select') or has_table_privilege('anon', 'public.timesheet_suggestions', 'select')));
select test.ok('PRIV signed-in browsers have NO privilege at all on the credential table or the OAuth transactions',
  not (has_table_privilege('authenticated', 'public.calendar_connection_secrets', 'select,insert,update,delete')
    or has_table_privilege('authenticated', 'public.calendar_oauth_transactions', 'select,insert,update,delete')));
select test.ok('PRIV signed-in browsers can only READ connections and suggestions (no direct write)',
  has_table_privilege('authenticated', 'public.calendar_connections', 'select') and has_table_privilege('authenticated', 'public.timesheet_suggestions', 'select')
  and not (has_table_privilege('authenticated', 'public.calendar_connections', 'insert,update,delete')
        or has_table_privilege('authenticated', 'public.timesheet_suggestions', 'insert,update,delete')));
select test.ok('PRIV the credential and server-side functions run for the service role only',
  not exists (
    select 1 from unnest(array[
      'public.calendar_oauth_begin(uuid,text,text,text,int)', 'public.calendar_oauth_consume(uuid,text,text)',
      'public.calendar_connection_save(uuid,text,text,text,text,text,text,timestamptz)', 'public.calendar_tokens_get(uuid,text)',
      'public.calendar_tokens_update(uuid,text,text,timestamptz,text)', 'public.calendar_connection_mark(uuid,text,text)',
      'public.calendar_connection_remove(uuid,text)', 'public.sync_timesheet_suggestions(uuid,text,text,date,jsonb)']) f
    where has_function_privilege('authenticated', f, 'execute') or has_function_privilege('anon', f, 'execute') or not has_function_privilege('service_role', f, 'execute')));
select test.ok('PRIV employees may accept, dismiss and read their day context; signed-out visitors may not',
  has_function_privilege('authenticated', 'public.accept_timesheet_suggestion(uuid,uuid,text,text,time,time,int,text)', 'execute')
  and has_function_privilege('authenticated', 'public.dismiss_timesheet_suggestion(uuid)', 'execute')
  and has_function_privilege('authenticated', 'public.timesheet_day_context(date)', 'execute')
  and not has_function_privilege('anon', 'public.accept_timesheet_suggestion(uuid,uuid,text,text,time,time,int,text)', 'execute')
  and not has_function_privilege('anon', 'public.dismiss_timesheet_suggestion(uuid)', 'execute'));

-- =====================================================================
-- B. OAuth transactions: bound to the person, single use, expiring
-- =====================================================================
set role service_role;
select test.noerr('OAUTH e1 begins a connection attempt', $$select public.calendar_oauth_begin(test.h('e1'), 'google_calendar', repeat('a', 64), 'v1.enc.verifier.x', 600)$$);
select test.ok('OAUTH another person cannot finish e1''s attempt', public.calendar_oauth_consume(test.h('e2'), 'google_calendar', repeat('a', 64)) is null);
select test.ok('OAUTH a wrong state finishes nothing', public.calendar_oauth_consume(test.h('e1'), 'google_calendar', repeat('b', 64)) is null);
select test.ok('OAUTH the right person finishes it once and gets the verifier back', public.calendar_oauth_consume(test.h('e1'), 'google_calendar', repeat('a', 64)) = 'v1.enc.verifier.x');
select test.ok('OAUTH the same state cannot be used twice (replay)', public.calendar_oauth_consume(test.h('e1'), 'google_calendar', repeat('a', 64)) is null);
select public.calendar_oauth_begin(test.h('e1'), 'google_calendar', repeat('c', 64), 'v1.enc.verifier.y', 600);
reset role;
update public.calendar_oauth_transactions set expires_at = now() - interval '1 minute' where state_hash = repeat('c', 64);
set role service_role;
select test.ok('OAUTH an expired attempt cannot be finished', public.calendar_oauth_consume(test.h('e1'), 'google_calendar', repeat('c', 64)) is null);
select test.err('OAUTH state hashes must be 64 hex characters', $$select public.calendar_oauth_begin(test.h('e1'), 'google_calendar', 'short', 'x', 600)$$, 'check constraint|state_hash');
reset role;

-- =====================================================================
-- C. Connections and encrypted tokens
-- =====================================================================
set role service_role;
select test.noerr('CONN e1 connects (tokens stored encrypted)', $$select public.calendar_connection_save(test.h('e1'), 'google_calendar', 'Emp1@Gmail.TEST', 'sub-e1', 'openid email cal', 'v1.access.e1.a', 'v1.refresh.e1.r', now() + interval '1 hour')$$);
select test.noerr('CONN e2 connects separately', $$select public.calendar_connection_save(test.h('e2'), 'google_calendar', 'emp2@gmail.test', 'sub-e2', 'openid email cal', 'v1.access.e2.a', 'v1.refresh.e2.r', now() + interval '1 hour')$$);
select test.ok('CONN two employees have two separate connections and two separate credential rows',
  (select count(*) from public.calendar_connections where user_id in (test.h('e1'), test.h('e2'))) = 2
  and (select count(distinct connection_id) from public.calendar_connection_secrets) = 2);
select test.ok('CONN the account e-mail is stored in lower case', (select connected_account_email from public.calendar_connections where user_id = test.h('e1')) = 'emp1@gmail.test');
select test.ok('CONN tokens_get returns the stored ciphertext for the right person only',
  (select encrypted_refresh_token from public.calendar_tokens_get(test.h('e1'), 'google_calendar')) = 'v1.refresh.e1.r'
  and (select encrypted_refresh_token from public.calendar_tokens_get(test.h('e2'), 'google_calendar')) = 'v1.refresh.e2.r');
select public.calendar_tokens_update(test.h('e1'), 'google_calendar', 'v1.access.e1.b', now() + interval '2 hours', null) as updated \gset
select test.ok('CONN a refreshed access token replaces the old one and keeps the refresh token when Google sent no new one',
  :'updated' = 't' and (select encrypted_access_token = 'v1.access.e1.b' and encrypted_refresh_token = 'v1.refresh.e1.r' from public.calendar_tokens_get(test.h('e1'), 'google_calendar')));
select public.calendar_tokens_update(test.h('e1'), 'google_calendar', 'v1.access.e1.c', now() + interval '2 hours', 'v1.refresh.e1.r2') as updated \gset
select test.ok('CONN a new refresh token from Google replaces the old one',
  :'updated' = 't' and (select encrypted_refresh_token from public.calendar_tokens_get(test.h('e1'), 'google_calendar')) = 'v1.refresh.e1.r2');
select test.noerr('CONN reconnecting without a new refresh token keeps the stored one', $$select public.calendar_connection_save(test.h('e1'), 'google_calendar', 'emp1@gmail.test', 'sub-e1', 'openid email cal', 'v1.access.e1.d', null, now() + interval '1 hour')$$);
select test.ok('CONN … and still has exactly one connection',
  (select count(*) from public.calendar_connections where user_id = test.h('e1')) = 1
  and (select encrypted_refresh_token from public.calendar_tokens_get(test.h('e1'), 'google_calendar')) = 'v1.refresh.e1.r2');
select test.err('CONN an invalid provider name is refused', $$select public.calendar_connection_save(test.h('e1'), 'Google Calendar!', 'a@b.test', 's', '', 'x', 'y', now())$$, 'check constraint|provider');
select test.err('CONN an inactive or unknown person cannot be connected', $$select public.calendar_connection_save(gen_random_uuid(), 'google_calendar', 'a@b.test', 's', '', 'x', 'y', now())$$, 'Not allowed');
select test.noerr('CONN e3 connects', $$select public.calendar_connection_save(test.h('e3'), 'google_calendar', 'emp3@gmail.test', 's3', '', 'a3', 'r3', now() + interval '1 hour')$$);
reset role;

-- =====================================================================
-- D. Data isolation: each person sees only their own
-- =====================================================================
select test.login(test.h('e1')); set role authenticated;
select test.ok('ISO e1 sees exactly their own connection', (select count(*) from public.calendar_connections) = 1 and (select connected_account_email from public.calendar_connections) = 'emp1@gmail.test');
select test.err('ISO e1 cannot read the credential table', $$select * from public.calendar_connection_secrets$$, 'permission denied');
select test.err('ISO e1 cannot read OAuth transactions', $$select * from public.calendar_oauth_transactions$$, 'permission denied');
select test.err('ISO e1 cannot call the token function', $$select * from public.calendar_tokens_get(auth.uid(), 'google_calendar')$$, 'permission denied');
select test.err('ISO e1 cannot write a connection row directly', $$update public.calendar_connections set connected_account_email = 'x@y.test'$$, 'permission denied');
select test.err('ISO e1 cannot invent a suggestion', $$insert into public.timesheet_suggestions(user_id, provider, source_calendar_id, external_event_id, work_date, start_time, end_time, suggested_duration_minutes) values (auth.uid(), 'google_calendar', 'x', 'y', current_date, '09:00', '10:00', 60)$$, 'permission denied');
reset role; select test.logout();
select test.login(test.h('e2')); set role authenticated;
select test.ok('ISO e2 sees only their own connection', (select count(*) from public.calendar_connections) = 1 and (select connected_account_email from public.calendar_connections) = 'emp2@gmail.test');
reset role; select test.logout();
create temp table u19_seen(who text, conns int, sugs int);
grant all on u19_seen to authenticated;
do $$
declare r record; c int; s int;
begin
  for r in select * from (values ('manager', test.h('b1')), ('pm', test.h('d1')), ('hr', test.h('c2')), ('chro', test.h('c1')), ('ceo', test.h('f1')), ('admin', test.h('a1'))) v(w, id) loop
    perform set_config('request.jwt.claim.sub', r.id::text, false);
    execute 'set local role authenticated';
    select count(*) into c from public.calendar_connections;
    select count(*) into s from public.timesheet_suggestions;
    execute 'reset role';
    insert into u19_seen values (r.w, c, s);
  end loop;
end $$;
select test.logout();
select test.ok('ISO … confirmed role by role: connections and suggestions are invisible to everyone but their owner',
  (select count(*) from u19_seen) = 6 and (select coalesce(sum(conns + sugs), 0) from u19_seen) = 0);

-- =====================================================================
-- E. Import (sync): duplicates, changes, cancellations, authorised projects only
-- =====================================================================
set role service_role;
select test.ok('SYNC first import stores each meeting once',
  (public.sync_timesheet_suggestions(test.h('e1'), 'google_calendar', 'emp1@gmail.test', public.org_today(), jsonb_build_array(
     test.item('ev-A', 'U19A - Project Planning Meeting', test.pid('U19A'), '09:00', '10:30'),
     test.item('ev-B', 'Weekly sync', null, '11:00', '12:00'),
     test.item('ev-C', 'Joint review', null, '11:30', '12:30', array[test.pid('U19A'), test.pid('U19B')]),
     test.item('ev-D', 'Beta workshop', test.pid('U19B'), '14:00', '15:00'),
     test.item('ev-bad', 'Backwards', null, '16:00', '15:00'))))->>'inserted' = '4');
select test.ok('SYNC an item with an end before its start is skipped, never invented', test.nsug(test.h('e1')) = 4);
select test.ok('SYNC all four start pending', (select count(*) from public.timesheet_suggestions where user_id = test.h('e1') and status = 'pending') = 4);
select test.ok('SYNC the duration is calculated from the timestamps (09:00–10:30 = 90 minutes)',
  (select suggested_duration_minutes from public.timesheet_suggestions where user_id = test.h('e1') and external_event_id = 'ev-A') = 90);
select test.ok('SYNC a project the person may log time on is kept',
  (select suggested_project_id from public.timesheet_suggestions where user_id = test.h('e1') and external_event_id = 'ev-A') = test.pid('U19A'));
select test.ok('SYNC a project the person is NOT assigned to is never suggested',
  (select suggested_project_id is null from public.timesheet_suggestions where user_id = test.h('e1') and external_event_id = 'ev-D'));
select test.ok('SYNC candidate projects are cut down to the ones the person may use',
  (select candidate_project_ids = array[test.pid('U19A')] from public.timesheet_suggestions where user_id = test.h('e1') and external_event_id = 'ev-C'));
select test.ok('SYNC the same calendar again creates no duplicates',
  (public.sync_timesheet_suggestions(test.h('e1'), 'google_calendar', 'emp1@gmail.test', public.org_today(), jsonb_build_array(
     test.item('ev-A', 'U19A - Project Planning Meeting', test.pid('U19A'), '09:00', '10:30'),
     test.item('ev-B', 'Weekly sync', null, '11:00', '12:00'),
     test.item('ev-C', 'Joint review', null, '11:30', '12:30', array[test.pid('U19A'), test.pid('U19B')]),
     test.item('ev-D', 'Beta workshop', test.pid('U19B'), '14:00', '15:00'))))->>'inserted' = '0' and test.nsug(test.h('e1')) = 4);
select (public.sync_timesheet_suggestions(test.h('e1'), 'google_calendar', 'emp1@gmail.test', public.org_today(), jsonb_build_array(
     test.item('ev-A', 'U19A - Project Planning Meeting', test.pid('U19A'), '09:00', '10:30'),
     test.item('ev-B', 'Weekly sync (moved)', null, '11:00', '11:45'),
     test.item('ev-C', 'Joint review', null, '11:30', '12:30', array[test.pid('U19A'), test.pid('U19B')]),
     test.item('ev-D', 'Beta workshop', test.pid('U19B'), '14:00', '15:00'))))->>'updated' as r \gset
select test.ok('SYNC a pending meeting that moved follows the calendar',
  :'r' = '1'
  and (select end_time = '11:45' and suggested_duration_minutes = 45 and event_title = 'Weekly sync (moved)' from public.timesheet_suggestions where user_id = test.h('e1') and external_event_id = 'ev-B'));
select (public.sync_timesheet_suggestions(test.h('e1'), 'google_calendar', 'emp1@gmail.test', public.org_today(), jsonb_build_array(
     test.item('ev-A', 'U19A - Project Planning Meeting', test.pid('U19A'), '09:00', '10:30'),
     test.item('ev-B', 'Weekly sync (moved)', null, '11:00', '11:45'),
     test.item('ev-D', 'Beta workshop', test.pid('U19B'), '14:00', '15:00'))))->>'withdrawn' as r \gset
select test.ok('SYNC a pending meeting that is gone from the calendar is withdrawn',
  :'r' = '1'
  and test.sstat(test.h('e1'), 'ev-C') = 'withdrawn');
select (public.sync_timesheet_suggestions(test.h('e1'), 'google_calendar', 'emp1@gmail.test', public.org_today(), jsonb_build_array(
     test.item('ev-A', 'U19A - Project Planning Meeting', test.pid('U19A'), '09:00', '10:30'),
     test.item('ev-B', 'Weekly sync (moved)', null, '11:00', '11:45'),
     test.item('ev-C', 'Joint review', null, '11:30', '12:30', array[test.pid('U19A'), test.pid('U19B')]),
     test.item('ev-D', 'Beta workshop', test.pid('U19B'), '14:00', '15:00'))))->>'updated' as r \gset
select test.ok('SYNC … and it comes back as pending if the meeting returns',
  :'r' = '1'
  and test.sstat(test.h('e1'), 'ev-C') = 'pending');
select (public.sync_timesheet_suggestions(test.h('e2'), 'google_calendar', 'emp2@gmail.test', public.org_today(),
     jsonb_build_array(test.item('ev-A', 'Standup', test.pid('U19B'), '09:00', '09:30'))))->>'inserted' as r \gset
select test.ok('SYNC the same event id for ANOTHER person is a separate row (ids are scoped to the person)',
  :'r' = '1'
  and test.nsug(test.h('e1')) = 4 and test.nsug(test.h('e2')) = 1);
select (public.sync_timesheet_suggestions(test.h('e2'), 'google_calendar', 'other@gmail.test', public.org_today(),
     jsonb_build_array(test.item('ev-A', 'Other calendar', null, '10:00', '10:30'))))->>'inserted' as r \gset
select test.ok('SYNC the same event id in ANOTHER calendar of the same person is a separate row',
  :'r' = '1' and test.nsug(test.h('e2')) = 2);
select test.err('SYNC a list that is not a list is refused', $$select public.sync_timesheet_suggestions(test.h('e1'), 'google_calendar', 'emp1@gmail.test', public.org_today(), '{"a":1}'::jsonb)$$, 'Invalid suggestion list');
select test.err('SYNC a person without time tracking gets no suggestions',
  $$select public.sync_timesheet_suggestions(test.h('f1'), 'google_calendar', 'x@y.test', public.org_today(), '[]'::jsonb)$$, 'Not allowed');
select test.ok('SYNC last_synced_at is set on the connection', (select last_synced_at is not null from public.calendar_connections where user_id = test.h('e1')));
reset role;

-- =====================================================================
-- F. Dismiss
-- =====================================================================
select test.login(test.h('e2')); set role authenticated;
select test.ok('DISMISS another employee cannot dismiss e1''s suggestion', public.dismiss_timesheet_suggestion(test.sid(test.h('e1'), 'ev-D')) = false);
reset role; select test.logout();
select test.login(test.h('e1')); set role authenticated;
select test.ok('DISMISS e1 dismisses a suggestion (no entry is created)', public.dismiss_timesheet_suggestion(test.sid(test.h('e1'), 'ev-D')) = true and test.nent(test.h('e1')) = 0);
select test.ok('DISMISS dismissing again does nothing', public.dismiss_timesheet_suggestion(test.sid(test.h('e1'), 'ev-D')) = false);
select test.err('DISMISS a dismissed suggestion cannot be accepted',
  $$select public.accept_timesheet_suggestion(test.sid(auth.uid(), 'ev-D'), test.pid('U19A'), 't', 'd', '14:00', '15:00', 0, null)$$, 'SUGGESTION_DISMISSED');
reset role; select test.logout();
set role service_role;
select test.ok('DISMISS syncing again does not bring a dismissed suggestion back',
  (public.sync_timesheet_suggestions(test.h('e1'), 'google_calendar', 'emp1@gmail.test', public.org_today(), jsonb_build_array(
     test.item('ev-A', 'U19A - Project Planning Meeting', test.pid('U19A'), '09:00', '10:30'),
     test.item('ev-B', 'Weekly sync (moved)', null, '11:00', '11:45'),
     test.item('ev-C', 'Joint review', null, '11:30', '12:30', array[test.pid('U19A'), test.pid('U19B')]),
     test.item('ev-D', 'Beta workshop', test.pid('U19B'), '14:00', '15:00'))))->>'inserted' = '0'
  and test.sstat(test.h('e1'), 'ev-D') = 'dismissed' and test.nsug(test.h('e1')) = 4);
reset role;

-- =====================================================================
-- G. Accept: one draft entry, atomically, with every normal rule
-- =====================================================================
select test.login(test.h('e2')); set role authenticated;
select test.err('ACCEPT another employee cannot accept e1''s suggestion',
  $$select public.accept_timesheet_suggestion(test.sid(test.h('e1'), 'ev-A'), test.pid('U19B'), 't', 'd', '09:00', '10:30', 0, null)$$, 'SUGGESTION_GONE');
reset role; select test.logout();

select test.login(test.h('e1')); set role authenticated;
select test.err('ACCEPT a project the employee is not assigned to is refused',
  $$select public.accept_timesheet_suggestion(test.sid(auth.uid(), 'ev-A'), test.pid('U19B'), 'Planning', 'd', '09:00', '10:30', 0, null)$$, 'not assigned to this project');
select test.ok('ACCEPT … and nothing was left behind (no entry, suggestion still pending)', test.nent(test.h('e1')) = 0 and test.sstat(test.h('e1'), 'ev-A') = 'pending');
select test.err('ACCEPT the end must be after the start', $$select public.accept_timesheet_suggestion(test.sid(auth.uid(), 'ev-A'), test.pid('U19A'), 'Planning', 'd', '10:30', '10:30', 0, null)$$, 'end time must be later');
select test.err('ACCEPT a missing task or description is refused by the entry rules',
  $$select public.accept_timesheet_suggestion(test.sid(auth.uid(), 'ev-A'), test.pid('U19A'), '', '', '09:00', '10:30', 0, null)$$, 'Task|description');
-- overlapping pending suggestions must be resolved first (ev-B 11:00–11:45 and ev-C 11:30–12:30 overlap)
select test.err('ACCEPT an overlap with another pending suggestion must be resolved first',
  $$select public.accept_timesheet_suggestion(test.sid(auth.uid(), 'ev-B'), test.pid('U19A'), 'Weekly sync', 'd', '11:00', '11:45', 0, null)$$, 'SUGGESTION_OVERLAP_SUGGESTION');
select test.ok('ACCEPT … editing the times so they no longer overlap resolves it',
  public.accept_timesheet_suggestion(test.sid(auth.uid(), 'ev-B'), test.pid('U19A'), 'Weekly sync', 'edited description', '11:00', '11:30', 5, null) is not null);
select test.ok('ACCEPT the edited values (not the suggested ones) became the draft entry',
  (select end_time = '11:30' and break_min = 5 and description = 'edited description' and task = 'Weekly sync' and status::text = 'draft'
     from public.time_entries where user_id = auth.uid() and work_date = public.org_today()));
select test.ok('ACCEPT the suggestion is marked accepted and linked to that entry',
  (select s.status = 'accepted' and s.accepted_time_entry_id = e.id from public.timesheet_suggestions s join public.time_entries e on e.id = s.accepted_time_entry_id where s.external_event_id = 'ev-B'));
select test.ok('ACCEPT nothing was submitted for approval',
  (select coalesce(bool_and(status = 'draft'), true) from public.daily_timesheets where user_id = auth.uid() and work_date = public.org_today())
  and not exists (select 1 from public.daily_timesheets where user_id = auth.uid() and status <> 'draft'));
select test.err('ACCEPT accepting the same suggestion twice does not create a second entry',
  $$select public.accept_timesheet_suggestion(test.sid(auth.uid(), 'ev-B'), test.pid('U19A'), 'Weekly sync', 'd', '11:00', '11:30', 0, null)$$, 'SUGGESTION_ACCEPTED');
select test.ok('ACCEPT … still exactly one entry', test.nent(test.h('e1')) = 1);
select test.err('ACCEPT an overlap with an existing timesheet entry is refused (the same hours are never counted twice)',
  $$select public.accept_timesheet_suggestion(test.sid(auth.uid(), 'ev-C'), test.pid('U19A'), 'Joint', 'd', '11:15', '12:30', 0, null)$$, 'SUGGESTION_OVERLAP_ENTRY');
select public.accept_timesheet_suggestion(test.sid(auth.uid(), 'ev-C'), test.pid('U19A'), 'Joint review', 'd', '11:30', '12:30', 0, null) is not null as r \gset
select test.ok('ACCEPT … after moving the start it is accepted (second entry)', :'r' = 't' and test.nent(test.h('e1')) = 2);
reset role; select test.logout();

-- a withdrawn suggestion cannot be accepted
set role service_role;
select public.sync_timesheet_suggestions(test.h('e1'), 'google_calendar', 'emp1@gmail.test', public.org_today(), jsonb_build_array(
  test.item('ev-A', 'U19A - Project Planning Meeting', test.pid('U19A'), '09:00', '10:30'),
  test.item('ev-B', 'Weekly sync (moved)', null, '11:00', '11:45'),
  test.item('ev-C', 'Joint review', null, '11:30', '12:30'),
  test.item('ev-D', 'Beta workshop', test.pid('U19B'), '14:00', '15:00'),
  test.item('ev-W', 'Soon cancelled', null, '16:00', '16:30')));
select public.sync_timesheet_suggestions(test.h('e1'), 'google_calendar', 'emp1@gmail.test', public.org_today(), jsonb_build_array(
  test.item('ev-A', 'U19A - Project Planning Meeting', test.pid('U19A'), '09:00', '10:30'),
  test.item('ev-B', 'Weekly sync (moved)', null, '11:00', '11:45'),
  test.item('ev-C', 'Joint review', null, '11:30', '12:30'),
  test.item('ev-D', 'Beta workshop', test.pid('U19B'), '14:00', '15:00')));
reset role;
select test.ok('ACCEPT a suggestion for a meeting that was cancelled is withdrawn', test.sstat(test.h('e1'), 'ev-W') = 'withdrawn');
select test.login(test.h('e1')); set role authenticated;
select test.err('ACCEPT … and cannot be accepted',
  $$select public.accept_timesheet_suggestion(test.sid(auth.uid(), 'ev-W'), test.pid('U19A'), 't', 'd', '16:00', '16:30', 0, null)$$, 'SUGGESTION_WITHDRAWN');
reset role; select test.logout();

-- the calendar event changed or disappeared AFTER it was accepted: recorded only, the entry is never touched
set role service_role;
select (public.sync_timesheet_suggestions(test.h('e1'), 'google_calendar', 'emp1@gmail.test', public.org_today(), jsonb_build_array(
     test.item('ev-A', 'U19A - Project Planning Meeting', test.pid('U19A'), '09:00', '10:30'),
     test.item('ev-B', 'Weekly sync (moved again)', null, '12:00', '12:45'),
     test.item('ev-C', 'Joint review', null, '11:30', '12:30'),
     test.item('ev-D', 'Beta workshop', test.pid('U19B'), '14:00', '15:00'))))->>'recorded_changes' as r \gset
select test.ok('CHANGE a meeting accepted earlier that moved in the calendar is only RECORDED',
  :'r' = '1'
  and (select source_change->>'kind' = 'changed' and source_change->>'start' = '12:00' from public.timesheet_suggestions where user_id = test.h('e1') and external_event_id = 'ev-B'));
reset role;
select test.ok('CHANGE … the timesheet entry and the accepted suggestion keep their values',
  (select e.start_time = '11:00' and e.end_time = '11:30' and s.status = 'accepted' and s.start_time = '11:00'
     from public.timesheet_suggestions s join public.time_entries e on e.id = s.accepted_time_entry_id where s.user_id = test.h('e1') and s.external_event_id = 'ev-B'));
set role service_role;
select (public.sync_timesheet_suggestions(test.h('e1'), 'google_calendar', 'emp1@gmail.test', public.org_today(), jsonb_build_array(
     test.item('ev-A', 'U19A - Project Planning Meeting', test.pid('U19A'), '09:00', '10:30'),
     test.item('ev-C', 'Joint review', null, '11:30', '12:30'),
     test.item('ev-D', 'Beta workshop', test.pid('U19B'), '14:00', '15:00'))))->>'recorded_changes' as r \gset
select test.ok('CHANGE a meeting accepted earlier that was cancelled is recorded, the entry stays',
  :'r' = '1'
  and (select source_change->>'kind' = 'cancelled' from public.timesheet_suggestions where user_id = test.h('e1') and external_event_id = 'ev-B')
  and test.nent(test.h('e1')) = 2);
reset role;

-- the editing window: a reviewed or expired timesheet takes no new entries (same rule as a typed entry)
select test.login(test.h('e1')); set role authenticated;
select test.noerr('WINDOW e1 submits the day', $$select public.submit_timesheet_day(public.org_today())$$);
reset role; select test.logout();
update public.daily_timesheets set edit_until = now() - interval '1 minute' where user_id = test.h('e1') and work_date = public.org_today();
select test.login(test.h('e1')); set role authenticated;
select test.err('WINDOW after the 30-minute editing period a suggestion can no longer be accepted',
  $$select public.accept_timesheet_suggestion(test.sid(auth.uid(), 'ev-A'), test.pid('U19A'), 'Planning', 'd', '09:00', '10:30', 0, null)$$, 'editing period|can no longer');
select test.ok('WINDOW … nothing was added and the suggestion is still pending', test.nent(test.h('e1')) = 2 and test.sstat(test.h('e1'), 'ev-A') = 'pending');
reset role; select test.logout();

-- =====================================================================
-- H. Approved leave
-- =====================================================================
set session_replication_role = replica;
insert into public.leave_requests(id, user_id, type, start_date, end_date, half, days, reason, status)
values ('0e0000aa-0000-0000-0000-000000000001', test.h('e3'), 'annual', public.org_today(), public.org_today(), 'AM', 0.5, 'u19 leave', 'approved');
insert into public.leave_time_records(leave_request_id, user_id, work_date, leave_type, leave_session, leave_minutes, status)
values ('0e0000aa-0000-0000-0000-000000000001', test.h('e3'), public.org_today(), 'annual', 'AM', 240, 'active');
set session_replication_role = origin;
set role service_role;
select public.sync_timesheet_suggestions(test.h('e3'), 'google_calendar', 'emp3@gmail.test', public.org_today(), jsonb_build_array(
  test.item('lv-1', 'U19A morning meeting', test.pid('U19A'), '10:00', '11:00'),
  test.item('lv-2', 'U19A late meeting', test.pid('U19A'), '16:00', '17:00')));
reset role;
select test.login(test.h('e3')); set role authenticated;
select test.ok('LEAVE the day context tells the card about the approved morning leave',
  (public.timesheet_day_context(public.org_today())->'leave_sessions') = '["AM"]'::jsonb);
select test.err('LEAVE a suggestion that overlaps approved leave cannot be accepted',
  $$select public.accept_timesheet_suggestion(test.sid(auth.uid(), 'lv-1'), test.pid('U19A'), 'Morning', 'd', '10:00', '11:00', 0, null)$$, 'approved morning leave');
select test.ok('LEAVE … the suggestion stays pending and no entry exists', test.nent(test.h('e3')) = 0 and test.sstat(test.h('e3'), 'lv-1') = 'pending');
select test.ok('LEAVE a suggestion outside the leave session can be accepted',
  public.accept_timesheet_suggestion(test.sid(auth.uid(), 'lv-2'), test.pid('U19A'), 'Late', 'd', '16:00', '17:00', 0, null) is not null);
reset role; select test.logout();

-- =====================================================================
-- I. Employees without a calendar connection still use the manual workflow
-- =====================================================================
select test.login(test.h('e4')); set role authenticated;
select test.ok('MANUAL an employee with no Google connection sees no connection and no suggestions', (select count(*) from public.calendar_connections) = 0 and (select count(*) from public.timesheet_suggestions) = 0);
select test.noerr('MANUAL … and adds a time entry by hand as before',
  $$insert into public.time_entries(project_id, work_date, task, description, start_time, end_time, break_min) values (test.pid('U19A'), public.org_today(), 'Manual', 'typed by hand', '09:00', '10:00', 0)$$);
select test.ok('MANUAL … the day context works for them too', (public.timesheet_day_context(public.org_today())->>'day_start_min') is not null);
select test.noerr('MANUAL … and submits the day normally', $$select public.submit_timesheet_day(public.org_today())$$);
select test.ok('MANUAL … it is waiting for the approver (nothing automatic)', (select status::text from public.daily_timesheets where user_id = auth.uid() and work_date = public.org_today()) = 'submitted');
reset role; select test.logout();

-- =====================================================================
-- J. Mark (revoked / expired) and disconnect
-- =====================================================================
set role service_role;
select test.noerr('REVOKE revoked authorisation wipes the tokens and asks for a reconnect', $$select public.calendar_connection_mark(test.h('e2'), 'google_calendar', 'revoked')$$);
select test.ok('REVOKE … status needs_reconnect, no tokens left',
  (select connection_status = 'needs_reconnect' and status_detail = 'revoked' from public.calendar_connections where user_id = test.h('e2'))
  and (select encrypted_access_token is null and encrypted_refresh_token is null from public.calendar_tokens_get(test.h('e2'), 'google_calendar')));
select test.ok('REVOKE … a refresh cannot be stored for a connection that needs reconnecting', public.calendar_tokens_update(test.h('e2'), 'google_calendar', 'x', now(), 'y') = false);
select test.err('REVOKE an unknown reason is refused', $$select public.calendar_connection_mark(test.h('e2'), 'google_calendar', 'whatever')$$, 'Unknown status detail');
select test.noerr('REVOKE reconnecting makes it active again', $$select public.calendar_connection_save(test.h('e2'), 'google_calendar', 'emp2@gmail.test', 'sub-e2', '', 'a', 'r', now() + interval '1 hour')$$);
select test.ok('REVOKE … active, no leftover reason', (select connection_status = 'active' and status_detail is null from public.calendar_connections where user_id = test.h('e2')));
select (select count(*) from public.timesheet_suggestions where user_id = test.h('e2') and status = 'pending') as before_n \gset
select public.calendar_connection_save(test.h('e2'), 'google_calendar', 'new-account@gmail.test', 'sub-new', '', 'a', null, now() + interval '1 hour') is not null as r \gset
select test.ok('REVOKE switching to another Google account withdraws the pending suggestions of the old calendar',
  :before_n = 2 and :'r' = 't' and (select count(*) from public.timesheet_suggestions where user_id = test.h('e2') and status = 'pending') = 0);
reset role;

create temp table u19_before as select
  (select count(*) from public.time_entries where user_id = test.h('e1')) as entries,
  (select count(*) from public.timesheet_suggestions where user_id = test.h('e1') and status = 'accepted') as accepted;
set role service_role;
select test.ok('DISCONNECT e1 disconnects', public.calendar_connection_remove(test.h('e1'), 'google_calendar') = true);
select test.ok('DISCONNECT the connection and its credentials are gone',
  not exists (select 1 from public.calendar_connections where user_id = test.h('e1'))
  and not exists (select 1 from public.calendar_tokens_get(test.h('e1'), 'google_calendar')));
reset role;
select test.ok('DISCONNECT credential rows of e1 are gone, e2''s are untouched',
  (select count(*) from public.calendar_connection_secrets s join public.calendar_connections c on c.id = s.connection_id where c.user_id = test.h('e1')) = 0
  and (select count(*) from public.calendar_connection_secrets s join public.calendar_connections c on c.id = s.connection_id where c.user_id = test.h('e2')) = 1);
select test.ok('DISCONNECT unaccepted suggestions are removed, accepted ones kept',
  (select count(*) from public.timesheet_suggestions where user_id = test.h('e1') and status <> 'accepted') = 0
  and (select count(*) from public.timesheet_suggestions where user_id = test.h('e1') and status = 'accepted') = (select accepted from u19_before));
select test.ok('DISCONNECT confirmed timesheet entries remain intact', (select count(*) from public.time_entries where user_id = test.h('e1')) = (select entries from u19_before));
set role service_role;
select test.ok('DISCONNECT disconnecting again reports nothing to do', public.calendar_connection_remove(test.h('e1'), 'google_calendar') = false);
reset role;
select test.ok('AUDIT connecting, accepting and disconnecting are in the audit log (without any token)',
  exists (select 1 from public.audit_logs where action = 'Google Calendar connected')
  and exists (select 1 from public.audit_logs where action = 'Calendar suggestion accepted')
  and exists (select 1 from public.audit_logs where action = 'Google Calendar disconnected')
  and not exists (select 1 from public.audit_logs where detail ~* 'v1\.(access|refresh)'));

-- ----- clean up ------------------------------------------------------------------
delete from public.time_entries where user_id::text like '0e000000-%';
update public.org_settings o set allowed_email_domain = s.allowed_email_domain from u19_org s where o.id;

\o
\echo ===== UPDATE 0019 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more UPDATE 0019 tests failed.';
  end if;
end $$;
