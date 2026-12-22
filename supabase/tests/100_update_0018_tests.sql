-- =====================================================================
-- LOCAL TEST FILE — DO NOT RUN IN SUPABASE.
-- UPDATE 0018: leave assistant calendar (schedule-aware, own schedule only),
-- the per-year figures the assistant relies on (leave_request_preview), and
-- project milestones (access control, validation, audit).
-- Runs on a database with every migration applied (0001 … 0018).
-- Uses its own accounts (prefix 0f…). Restores the settings it changes.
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
  select ('09000000-0000-0000-0000-0000000000' || p)::uuid
$$;
grant execute on function test.h(text) to authenticated;

-- keep what this file changes, so later suites see the database as it was
create temp table u18_org as
  select allowed_email_domain, work_days, day_start_min, break_start_min, break_end_min, day_end_min from public.org_settings where id;
create temp table u18_pol as select type, days_per_year from public.leave_policies;
create temp table u18_hol as select * from public.holidays;
delete from public.holidays;
update public.org_settings set allowed_email_domain = null where id;

insert into auth.users(id, email, raw_user_meta_data) values
 (test.h('f1'), 'ceo@u18.test',  '{"full_name":"U18 CEO"}'),
 (test.h('c1'), 'chro@u18.test', '{"full_name":"U18 CHRO"}'),
 (test.h('c2'), 'hr@u18.test',   '{"full_name":"U18 HR"}'),
 (test.h('b1'), 'mgr@u18.test',  '{"full_name":"U18 Manager"}'),
 (test.h('d1'), 'pm1@u18.test',  '{"full_name":"U18 PM One"}'),
 (test.h('d2'), 'pm2@u18.test',  '{"full_name":"U18 PM Two"}'),
 (test.h('e1'), 'emp1@u18.test', '{"full_name":"U18 Employee One"}'),
 (test.h('e2'), 'emp2@u18.test', '{"full_name":"U18 Employee Two"}'),
 (test.h('e3'), 'emp3@u18.test', '{"full_name":"U18 Employee Three"}')
on conflict (id) do nothing;
select public.operator_set_role(test.h('f1'), 'ceo', null, 'u18');
select public.operator_set_role(test.h('c1'), 'chro', test.h('f1'), 'u18');
select public.operator_set_role(test.h('c2'), 'hr', test.h('c1'), 'u18');
select public.operator_set_role(test.h('b1'), 'manager', test.h('c1'), 'u18');
select public.operator_set_role(test.h('d1'), 'pm', test.h('b1'), 'u18');
select public.operator_set_role(test.h('d2'), 'pm', test.h('b1'), 'u18');
select public.operator_set_role(test.h('e1'), 'employee', test.h('b1'), 'u18');
select public.operator_set_role(test.h('e2'), 'employee', test.h('b1'), 'u18');
select public.operator_set_role(test.h('e3'), 'employee', test.h('b1'), 'u18');
update public.profiles set active = true, emp_no = 'U18-' || right(id::text, 2) where id::text like '09000000-%';

-- helpers ---------------------------------------------------------------------
-- Is the date a working day in the calendar JSON? (scheduled and not a holiday)
create or replace function test.cal_working(cal jsonb, d date) returns boolean language sql immutable as $$
  select exists (select 1 from jsonb_array_elements(cal->'scheduled') s where (s->>0)::date = d)
     and not exists (select 1 from jsonb_array_elements(cal->'holidays') h where (h->>'date')::date = d)
$$;
-- number of dates in the next 730 days where the calendar disagrees with the leave workflow's is_work_day()
create or replace function test.cal_mismatches(p_user uuid, cal jsonb) returns int language sql stable as $$
  select count(*)::int from generate_series((cal->>'from')::date, (cal->>'to')::date, interval '1 day') g(ts)
   where test.cal_working(cal, g.ts::date) is distinct from public.is_work_day(p_user, g.ts::date)
$$;
create or replace function test.cal(p_user uuid) returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform set_config('request.jwt.claim.sub', p_user::text, false);
  execute 'set local role authenticated';
  r := public.leave_assist_calendar();
  execute 'reset role';
  perform set_config('request.jwt.claim.sub', '', false);
  return r;
end $$;
grant execute on all functions in schema test to authenticated;

-- ===================== 1. Calendar basics and permissions =====================
select test.login(test.h('e1')); set role authenticated;
select test.ok('CAL covers 730 days starting today (company time zone)',
  (public.leave_assist_calendar()->>'from')::date = public.org_today()
  and (public.leave_assist_calendar()->>'to')::date = public.org_today() + 729);
select test.ok('CAL days parameter is respected', (public.leave_assist_calendar(10)->>'to')::date = public.org_today() + 9);
select test.err('CAL zero days refused', $$select public.leave_assist_calendar(0)$$, 'between 1 and 800');
select test.err('CAL more than 800 days refused', $$select public.leave_assist_calendar(801)$$, 'between 1 and 800');
reset role; select test.logout();

select test.login(test.h('f1')); set role authenticated;
select test.err('CAL the CEO has no personal leave', $$select public.leave_assist_calendar()$$, 'Not allowed');
reset role; select test.logout();
select test.err('CAL needs a signed-in user', $$select public.leave_assist_calendar()$$, 'Not allowed');
select test.ok('CAL anon cannot execute', not has_function_privilege('anon', 'public.leave_assist_calendar(integer)', 'execute'));
select test.ok('CAL authenticated can execute', has_function_privilege('authenticated', 'public.leave_assist_calendar(integer)', 'execute'));

-- default Monday–Friday week
update public.org_settings set work_days = '{1,2,3,4,5}', day_start_min = 540, break_start_min = 780, break_end_min = 840, day_end_min = 1080 where id;
select test.ok('CAL default week: agrees with is_work_day() on every date',
  test.cal_mismatches(test.h('e1'), test.cal(test.h('e1'))) = 0);
select test.ok('CAL default week: no Saturday or Sunday scheduled',
  not exists (select 1 from jsonb_array_elements(test.cal(test.h('e1'))->'scheduled') s where extract(isodow from (s->>0)::date) in (6, 7)));

-- ===================== 2. Saturday is a working day; a weekday is not =========
update public.org_settings set work_days = '{1,2,3,4,5,6}' where id;
select test.ok('CAL Saturday working day: Saturdays are scheduled',
  exists (select 1 from jsonb_array_elements(test.cal(test.h('e1'))->'scheduled') s where extract(isodow from (s->>0)::date) = 6));
select test.ok('CAL Saturday working day: agrees with is_work_day() on every date',
  test.cal_mismatches(test.h('e1'), test.cal(test.h('e1'))) = 0);

update public.org_settings set work_days = '{1,2,3,4,6,7}' where id;   -- Friday off, weekend on
select test.ok('CAL Friday off: no Friday scheduled, Sunday scheduled',
  not exists (select 1 from jsonb_array_elements(test.cal(test.h('e1'))->'scheduled') s where extract(isodow from (s->>0)::date) = 5)
  and exists (select 1 from jsonb_array_elements(test.cal(test.h('e1'))->'scheduled') s where extract(isodow from (s->>0)::date) = 7));
select test.ok('CAL Friday off: agrees with is_work_day() on every date',
  test.cal_mismatches(test.h('e1'), test.cal(test.h('e1'))) = 0);
update public.org_settings set work_days = '{1,2,3,4,5}' where id;

-- ===================== 3. Employee override differs from the company =========
insert into public.employee_work_schedules(user_id, effective_from, work_days, day_start_min, break_start_min, break_end_min, day_end_min, note)
values (test.h('e1'), public.org_today() - 5, '{2,3,4,5,6}', 540, 780, 840, 1080, 'u18 Tue–Sat');
select test.ok('CAL override: the employee works Saturdays, a colleague does not',
  exists (select 1 from jsonb_array_elements(test.cal(test.h('e1'))->'scheduled') s where extract(isodow from (s->>0)::date) = 6)
  and not exists (select 1 from jsonb_array_elements(test.cal(test.h('e2'))->'scheduled') s where extract(isodow from (s->>0)::date) = 6));
select test.ok('CAL override: Monday is a day off for the employee only',
  not exists (select 1 from jsonb_array_elements(test.cal(test.h('e1'))->'scheduled') s where extract(isodow from (s->>0)::date) = 1)
  and exists (select 1 from jsonb_array_elements(test.cal(test.h('e2'))->'scheduled') s where extract(isodow from (s->>0)::date) = 1));
select test.ok('CAL override: agrees with is_work_day() for both people',
  test.cal_mismatches(test.h('e1'), test.cal(test.h('e1'))) = 0 and test.cal_mismatches(test.h('e2'), test.cal(test.h('e2'))) = 0);

-- ===================== 4. The effective schedule changes inside the range =====
-- from today+40 the employee works Mon–Wed only, from today+80 Mon–Fri again
insert into public.employee_work_schedules(user_id, effective_from, work_days, day_start_min, break_start_min, break_end_min, day_end_min, note)
values (test.h('e1'), public.org_today() + 40, '{1,2,3}', 540, 780, 840, 1080, 'u18 Mon–Wed'),
       (test.h('e1'), public.org_today() + 80, '{1,2,3,4,5}', 540, 780, 840, 1080, 'u18 Mon–Fri');
select test.ok('CAL schedule change: before the change Saturday works',
  exists (select 1 from jsonb_array_elements(test.cal(test.h('e1'))->'scheduled') s
          where (s->>0)::date between public.org_today() and public.org_today() + 39 and extract(isodow from (s->>0)::date) = 6));
select test.ok('CAL schedule change: inside the Mon–Wed window nothing else works',
  not exists (select 1 from jsonb_array_elements(test.cal(test.h('e1'))->'scheduled') s
              where (s->>0)::date between public.org_today() + 40 and public.org_today() + 79 and extract(isodow from (s->>0)::date) > 3));
select test.ok('CAL schedule change: after the change Thursday works and Saturday does not',
  exists (select 1 from jsonb_array_elements(test.cal(test.h('e1'))->'scheduled') s
          where (s->>0)::date >= public.org_today() + 80 and extract(isodow from (s->>0)::date) = 4)
  and not exists (select 1 from jsonb_array_elements(test.cal(test.h('e1'))->'scheduled') s
          where (s->>0)::date >= public.org_today() + 80 and extract(isodow from (s->>0)::date) = 6));
select test.ok('CAL schedule change: agrees with is_work_day() on every date',
  test.cal_mismatches(test.h('e1'), test.cal(test.h('e1'))) = 0);
-- the days a request spanning the change consumes equal the calendar's working days (the workflow's own figure)
with c as (select test.cal(test.h('e1')) j)
select test.ok('CAL schedule change: employee_leave_days() over the change equals the calendar count',
  public.employee_leave_days(test.h('e1'), public.org_today() + 30, public.org_today() + 90)
  = (select count(*) from generate_series(public.org_today() + 30, public.org_today() + 90, interval '1 day') g(ts), c
      where test.cal_working(c.j, g.ts::date)));
delete from public.employee_work_schedules where user_id = test.h('e1');

-- ===================== 5. Holidays ===========================================
insert into public.holidays(holiday_date, name) values (public.org_today() + 100, 'U18 Holiday'), (public.org_today() + 101, 'U18 Holiday 2');
select test.ok('CAL holidays are listed with their names',
  (select count(*) = 2 from jsonb_array_elements(test.cal(test.h('e1'))->'holidays') h where h->>'name' like 'U18 Holiday%'));
with c as (select test.cal(test.h('e1')) j)
select test.ok('CAL holiday dates are not working days (agrees with is_work_day())',
  test.cal_mismatches(test.h('e1'), c.j) = 0 and not test.cal_working(c.j, public.org_today() + 100)) from c;
with c as (select test.cal(test.h('e1')) j)
select test.ok('CAL holiday inside a request: the workflow does not count it',
  public.employee_leave_days(test.h('e1'), public.org_today() + 98, public.org_today() + 103)
  = (select count(*) from generate_series(public.org_today() + 98, public.org_today() + 103, interval '1 day') g(ts), c
      where test.cal_working(c.j, g.ts::date))) from c;
delete from public.holidays;

-- ===================== 6. Half days with unequal sessions ====================
-- morning 60 min, afternoon 420 min
insert into public.employee_work_schedules(user_id, effective_from, work_days, day_start_min, break_start_min, break_end_min, day_end_min, note)
values (test.h('e1'), public.org_today() - 1, '{1,2,3,4,5,6,7}', 540, 600, 660, 1080, 'u18 unequal sessions');
select test.ok('HALF unequal sessions: the calendar reports 60 / 420 minutes',
  exists (select 1 from jsonb_array_elements(test.cal(test.h('e1'))->'scheduled') s
          where (s->>0)::date = public.org_today() + 7 and (s->>1)::int = 60 and (s->>2)::int = 420));
select test.ok('HALF unequal sessions: a half day consumes 0.5 whichever session is taken',
  public.employee_leave_days(test.h('e1'), public.org_today() + 7, public.org_today() + 7, 'AM') = 0.5
  and public.employee_leave_days(test.h('e1'), public.org_today() + 7, public.org_today() + 7, 'PM') = 0.5);
delete from public.employee_work_schedules where user_id = test.h('e1');
-- morning session with no scheduled time at all (day starts when the break starts)
insert into public.employee_work_schedules(user_id, effective_from, work_days, day_start_min, break_start_min, break_end_min, day_end_min, note)
values (test.h('e1'), public.org_today() - 1, '{1,2,3,4,5,6,7}', 600, 600, 660, 1080, 'u18 empty morning');
select test.ok('HALF empty morning: the calendar reports 0 morning minutes',
  exists (select 1 from jsonb_array_elements(test.cal(test.h('e1'))->'scheduled') s
          where (s->>0)::date = public.org_today() + 7 and (s->>1)::int = 0 and (s->>2)::int = 420));
select test.login(test.h('e1')); set role authenticated;
select test.ok('HALF empty morning: leave_request_preview reports 0 days and a zero session',
  (public.leave_request_preview('unpaid', public.org_today() + 7, public.org_today() + 7, 'AM')->>'days')::numeric = 0
  and (public.leave_request_preview('unpaid', public.org_today() + 7, public.org_today() + 7, 'AM')->>'zero_session')::boolean);
select test.ok('HALF empty morning: the afternoon is 0.5 day',
  (public.leave_request_preview('unpaid', public.org_today() + 7, public.org_today() + 7, 'PM')->>'days')::numeric = 0.5);
select test.err('HALF empty morning: submitting that session is refused',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, half, reason, status)
    values (auth.uid(), 'unpaid', public.org_today() + 7, public.org_today() + 7, 'AM', 'u18 empty morning', 'pending')$$,
  'no scheduled working time');
reset role; select test.logout();
delete from public.employee_work_schedules where user_id = test.h('e1');

-- ===================== 7. Per-year balances (the figures the assistant shows) =
-- Every date works, so the dates below are working days whatever year it is.
update public.org_settings set work_days = '{1,2,3,4,5,6,7}' where id;
update public.leave_policies set days_per_year = 1 where type = 'annual';
update public.leave_policies set days_per_year = 5 where type = 'casual';
update public.leave_policies set days_per_year = null where type = 'unpaid';
create temp table u18_y as select extract(year from public.org_today())::int + 1 as y;
grant select on u18_y to authenticated;
select test.login(test.h('e2')); set role authenticated;
select test.ok('YEAR Dec 31 + Jan 1 with 1 day allowed in each year: both years pass',
  (select bool_and((y->>'remaining_after')::numeric >= 0) and count(*) = 2
     from jsonb_array_elements(public.leave_request_preview('annual', make_date((select y from u18_y), 12, 31), make_date((select y from u18_y) + 1, 1, 1), 'none')->'years') y));
select test.ok('YEAR each year carries its own requested days (1 + 1, not 2 against one year)',
  (select count(*) = 2 and bool_and((y->>'requested')::numeric = 1)
     from jsonb_array_elements(public.leave_request_preview('annual', make_date((select y from u18_y), 12, 31), make_date((select y from u18_y) + 1, 1, 1), 'none')->'years') y)
  and (public.leave_request_preview('annual', make_date((select y from u18_y), 12, 31), make_date((select y from u18_y) + 1, 1, 1), 'none')->>'days')::numeric = 2);
select test.noerr('YEAR the same request really can be submitted (authoritative check agrees)',
  $$insert into public.leave_requests(user_id, type, start_date, end_date, half, reason, status)
    values (auth.uid(), 'annual', make_date((select y from u18_y), 12, 31), make_date((select y from u18_y) + 1, 1, 1), 'none', 'u18 cross-year', 'pending')$$);
select test.ok('PENDING the pending request now reduces both years (remaining_after -1 for a second identical request)',
  (select bool_and((y->>'pending')::numeric = 1 and (y->>'remaining_after')::numeric = -1)
     from jsonb_array_elements(public.leave_request_preview('annual', make_date((select y from u18_y), 12, 31), make_date((select y from u18_y) + 1, 1, 1), 'none')->'years') y));
select test.ok('PENDING editing the pending request excludes it from its own balance',
  (select bool_and((y->>'pending')::numeric = 0 and (y->>'remaining_after')::numeric = 0)
     from jsonb_array_elements(public.leave_request_preview('annual', make_date((select y from u18_y), 12, 31), make_date((select y from u18_y) + 1, 1, 1), 'none',
        (select id from public.leave_requests where user_id = auth.uid() and reason = 'u18 cross-year'))->'years') y));
reset role; select test.logout();

-- first year exhausted by an earlier pending request, second year free
select test.login(test.h('e3')); set role authenticated;
insert into public.leave_requests(user_id, type, start_date, end_date, half, reason, status)
values (auth.uid(), 'annual', make_date((select y from u18_y), 12, 30), make_date((select y from u18_y), 12, 30), 'none', 'u18 first year used', 'pending');
select test.ok('YEAR insufficient in the first year only: that year is identified',
  (select array_agg((y->>'year')::int order by (y->>'year')::int) filter (where (y->>'remaining_after')::numeric < 0)
     from jsonb_array_elements(public.leave_request_preview('annual', make_date((select y from u18_y), 12, 31), make_date((select y from u18_y) + 1, 1, 1), 'none')->'years') y)
  = array[(select y from u18_y)]);
select test.err('YEAR the database refuses that request and names the year',
  format($f$insert into public.leave_requests(user_id, type, start_date, end_date, half, reason, status)
    values (auth.uid(), 'annual', %L, %L, 'none', 'u18 should fail', 'pending')$f$,
    make_date((select y from u18_y), 12, 31), make_date((select y from u18_y) + 1, 1, 1)),
  format('Not enough annual leave in %s', (select y from u18_y)));
reset role; select test.logout();

-- second year exhausted, first year free
select test.login(test.h('e2')); set role authenticated;
select test.noerr('YEAR setup: cancel the earlier cross-year request', $$select public.cancel_leave((select id from public.leave_requests where user_id = auth.uid() and reason = 'u18 cross-year'))$$);
insert into public.leave_requests(user_id, type, start_date, end_date, half, reason, status)
values (auth.uid(), 'annual', make_date((select y from u18_y) + 1, 1, 2), make_date((select y from u18_y) + 1, 1, 2), 'none', 'u18 second year used', 'pending');
select test.ok('YEAR insufficient in the second year only: that year is identified',
  (select array_agg((y->>'year')::int order by (y->>'year')::int) filter (where (y->>'remaining_after')::numeric < 0)
     from jsonb_array_elements(public.leave_request_preview('annual', make_date((select y from u18_y), 12, 31), make_date((select y from u18_y) + 1, 1, 1), 'none')->'years') y)
  = array[(select y from u18_y) + 1]);
select test.err('YEAR the database refuses it and names the second year',
  format($f$insert into public.leave_requests(user_id, type, start_date, end_date, half, reason, status)
    values (auth.uid(), 'annual', %L, %L, 'none', 'u18 should fail 2', 'pending')$f$,
    make_date((select y from u18_y), 12, 31), make_date((select y from u18_y) + 1, 1, 1)),
  format('Not enough annual leave in %s', (select y from u18_y) + 1));
-- a request entirely next year reports exactly one year
select test.ok('YEAR a request entirely next year reports that year only',
  (select count(*) = 1 and min((y->>'year')::int) = (select y from u18_y)
     from jsonb_array_elements(public.leave_request_preview('casual', make_date((select y from u18_y), 3, 10), make_date((select y from u18_y), 3, 12), 'none')->'years') y));
-- unlimited leave type: explicit
select test.ok('UNLIMITED unpaid leave: unlimited = true, no allowance, no remaining figure',
  (select bool_and((y->>'unlimited')::boolean and (y->'allocated') = 'null'::jsonb and (y->'remaining_after') = 'null'::jsonb)
     from jsonb_array_elements(public.leave_request_preview('unpaid', make_date((select y from u18_y), 12, 31), make_date((select y from u18_y) + 1, 1, 1), 'none')->'years') y));
select test.ok('UNLIMITED a limited type is not reported as unlimited',
  (select not bool_or((y->>'unlimited')::boolean)
     from jsonb_array_elements(public.leave_request_preview('annual', make_date((select y from u18_y), 12, 31), make_date((select y from u18_y) + 1, 1, 1), 'none')->'years') y));
-- the calendar carries the configured allowances so "unlimited" can be told from "unknown"
select test.ok('POLICIES the calendar lists every leave type, unpaid as an explicit null',
  (select count(*) = 5 from jsonb_array_elements(public.leave_assist_calendar(5)->'policies') p)
  and (select (p->'days_per_year') = 'null'::jsonb from jsonb_array_elements(public.leave_assist_calendar(5)->'policies') p where p->>'type' = 'unpaid')
  and (select (p->>'days_per_year')::numeric = 1 from jsonb_array_elements(public.leave_assist_calendar(5)->'policies') p where p->>'type' = 'annual'));
reset role; select test.logout();

-- ===================== 8. Project milestones =================================
update public.org_settings set work_days = '{1,2,3,4,5}' where id;

-- an existing project with a deadline, created before any milestone exists
select test.login(test.h('d1')); set role authenticated;
insert into public.projects(code, name, pm_id, start_date, deadline) values ('U18A', 'U18 Alpha', auth.uid(), public.org_today(), public.org_today() + 60);
insert into public.projects(code, name, pm_id) values ('U18B', 'U18 Beta', auth.uid());
select public.assign_project_member((select id from public.projects where code = 'U18A'), test.h('e1'));
reset role; select test.logout();
select test.login(test.h('d2')); set role authenticated;
insert into public.projects(code, name, pm_id) values ('U18C', 'U18 Gamma', auth.uid());
reset role; select test.logout();
create temp table u18_p as select id, code from public.projects where code like 'U18%';
grant select on u18_p to authenticated;
select test.ok('MS no milestone exists for an existing project and its deadline is intact',
  (select count(*) = 0 from public.project_milestones)
  and (select deadline = public.org_today() + 60 from public.projects where code = 'U18A'));
select test.ok('MS table has row level security and no anonymous access',
  (select relrowsecurity from pg_class where oid = 'public.project_milestones'::regclass)
  and not has_table_privilege('anon', 'public.project_milestones', 'select'));

select test.login(test.h('d1')); set role authenticated;
select test.noerr('MS the PM adds a release milestone',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date)
    select id, 'Final release', 'release', public.org_today() + 70 from public.projects where code = 'U18A'$$);
select test.noerr('MS the PM adds a second release (different name)',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date)
    select id, 'Beta release', 'release', public.org_today() + 45 from public.projects where code = 'U18A'$$);
select test.noerr('MS the PM adds a launch',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date)
    select id, 'Public launch', 'launch', public.org_today() + 75 from public.projects where code = 'U18A'$$);
select test.ok('MS the release date differs from the project deadline',
  (select m.milestone_date <> p.deadline from public.project_milestones m join public.projects p on p.id = m.project_id where m.name = 'Final release'));
select test.ok('MS created_by is the PM who entered it',
  (select bool_and(created_by = auth.uid()) from public.project_milestones));
select test.err('MS duplicate name and type refused',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date)
    select id, ' final RELEASE ', 'release', public.org_today() + 99 from public.projects where code = 'U18A'$$, 'duplicate|unique');
select test.noerr('MS same name with another type is allowed',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date)
    select id, 'Final release', 'handover', public.org_today() + 80 from public.projects where code = 'U18A'$$);
select test.err('MS blank name refused',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date) select id, '   ', 'release', public.org_today() + 5 from public.projects where code = 'U18A'$$, 'required|check constraint');
select test.err('MS name over 120 characters refused',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date) select id, repeat('x', 121), 'release', public.org_today() + 5 from public.projects where code = 'U18A'$$, '120 characters');
select test.err('MS unknown type refused',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date) select id, 'Odd', 'party', public.org_today() + 5 from public.projects where code = 'U18A'$$, 'check constraint');
select test.err('MS absurd date refused',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date) select id, 'Odd date', 'release', date '3000-01-01' from public.projects where code = 'U18A'$$, 'check constraint');
select test.err('MS created_by cannot be forged',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date, created_by) select id, 'Forged', 'release', public.org_today() + 5, auth.uid() from public.projects where code = 'U18A'$$, 'permission denied');
select test.err('MS a milestone cannot be moved to another project',
  $$update public.project_milestones set project_id = (select id from public.projects where code = 'U18B') where name = 'Beta release'$$, 'permission denied');
select test.noerr('MS the PM edits a milestone date',
  $$update public.project_milestones set milestone_date = public.org_today() + 46 where name = 'Beta release'$$);
select test.ok('MS the edit was saved', (select milestone_date = public.org_today() + 46 from public.project_milestones where name = 'Beta release'));
reset role; select test.logout();
select test.ok('MS audit log has the add and change entries (read as operator)',
  (select count(*) >= 4 from public.audit_logs where action = 'Project milestone added' and detail like 'U18A%')
  and (select count(*) = 1 from public.audit_logs where action = 'Project milestone changed' and detail like 'U18A — Beta release%'));

-- who can read
select test.login(test.h('e1')); set role authenticated;
select test.ok('MS an assigned team member reads the project milestones', (select count(*) = 4 from public.project_milestones));
select test.err('MS a team member cannot add one',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date) values ((select id from u18_p where code = 'U18A'), 'Mine', 'release', public.org_today() + 5)$$, 'row-level security');
with u as (update public.project_milestones set milestone_date = public.org_today() + 1 returning id)
select test.ok('MS a team member cannot edit one (no row updated)', (select count(*) = 0 from u));
with u as (delete from public.project_milestones returning id)
select test.ok('MS a team member cannot delete one (no row deleted)', (select count(*) = 0 from u));
reset role; select test.logout();

select test.login(test.h('e2')); set role authenticated;
-- milestones are readable exactly when the project is (projects' own policy: with the five-day variant an
-- outside employee cannot read it; with the earlier variant every member can)
select test.ok('MS an employee outside the project sees its milestones only if they can read the project',
  (select count(*) = case when exists (select 1 from public.projects where code = 'U18A') then 4 else 0 end from public.project_milestones));
select test.err('MS ...and cannot add one',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date) values ((select id from u18_p where code = 'U18A'), 'Sneaky', 'release', public.org_today() + 5)$$, 'row-level security|violates');
reset role; select test.logout();

select test.login(test.h('d2')); set role authenticated;
select test.ok('MS another PM reads this project''s milestones only if they can read the project',
  (select count(*) = case when exists (select 1 from public.projects where code = 'U18A') then 4 else 0 end from public.project_milestones));
select test.err('MS another PM cannot add one',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date) values ((select id from u18_p where code = 'U18A'), 'Other PM', 'release', public.org_today() + 5)$$, 'row-level security');
with u as (update public.project_milestones set milestone_date = public.org_today() + 1 returning id)
select test.ok('MS another PM cannot edit (no row updated)', (select count(*) = 0 from u));
with u as (delete from public.project_milestones returning id)
select test.ok('MS another PM cannot delete (no row deleted)', (select count(*) = 0 from u));
select test.noerr('MS ...but can keep milestones on their own project',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date) select id, 'Gamma release', 'release', public.org_today() + 30 from public.projects where code = 'U18C'$$);
reset role; select test.logout();

select test.login(test.h('c2')); set role authenticated;
select test.ok('MS HR can read milestones (read-only)', (select count(*) = 5 from public.project_milestones));
select test.err('MS HR cannot add one',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date) values ((select id from u18_p where code = 'U18A'), 'HR', 'release', public.org_today() + 5)$$, 'row-level security');
with u as (delete from public.project_milestones returning id)
select test.ok('MS HR cannot delete one', (select count(*) = 0 from u));
reset role; select test.logout();
select test.login(test.h('c1')); set role authenticated;
select test.ok('MS the CHRO can read milestones', (select count(*) = 5 from public.project_milestones));
select test.err('MS the CHRO cannot add one',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date) values ((select id from u18_p where code = 'U18A'), 'CHRO', 'release', public.org_today() + 5)$$, 'row-level security');
reset role; select test.logout();
select test.login(test.h('f1')); set role authenticated;
select test.ok('MS the CEO can read milestones', (select count(*) = 5 from public.project_milestones));
with u as (update public.project_milestones set name = 'CEO edit' returning id)
select test.ok('MS the CEO cannot edit one', (select count(*) = 0 from u));
reset role; select test.logout();

-- archived projects keep their milestones but accept no changes
select test.login(test.h('d1')); set role authenticated;
update public.projects set status = 'archived' where code = 'U18A';
select test.err('MS no milestone can be added to an archived project',
  $$insert into public.project_milestones(project_id, name, kind, milestone_date) select id, 'Late', 'release', public.org_today() + 5 from public.projects where code = 'U18A'$$, 'archived');
select test.err('MS no milestone can be edited on an archived project',
  $$update public.project_milestones set milestone_date = public.org_today() + 5 where name = 'Beta release'$$, 'archived');
update public.projects set status = 'active' where code = 'U18A';
select test.noerr('MS the PM deletes a milestone', $$delete from public.project_milestones where name = 'Public launch'$$);
reset role; select test.logout();
select test.ok('MS the delete is audited (read as operator)', exists (select 1 from public.audit_logs where action = 'Project milestone removed' and detail like 'U18A — Public launch%'));

-- ----- clean up: put every setting back -------------------------------------
delete from public.project_milestones where project_id in (select id from public.projects where code like 'U18%');
update public.org_settings o set allowed_email_domain = s.allowed_email_domain, work_days = s.work_days, day_start_min = s.day_start_min,
       break_start_min = s.break_start_min, break_end_min = s.break_end_min, day_end_min = s.day_end_min from u18_org s where o.id;
update public.leave_policies p set days_per_year = s.days_per_year from u18_pol s where s.type = p.type;
delete from public.holidays;
insert into public.holidays select * from u18_hol;

\o
\echo ===== UPDATE 0018 RESULTS =====
select n, case when pass then 'PASS' else 'FAIL' end as result, name, case when pass then '' else detail end as detail
from test.results order by n;
select count(*) filter (where pass) as passed, count(*) filter (where not pass) as failed from test.results;
do $$ begin
  if exists (select 1 from test.results where not pass) then
    raise exception 'One or more UPDATE 0018 tests failed.';
  end if;
end $$;
