#!/usr/bin/env bash
# Disposable runner only. Work and review must serialize in either order.
set -euo pipefail
[[ "${PSQL_DB:-}" =~ ^stl_test_[0-9]+_[0-9]+$ ]] || { echo 'Use the disposable database from run_local_tests.sh.' >&2; exit 1; }
P=(psql -X -qAt -v ON_ERROR_STOP=1 -d "$PSQL_DB")
[[ $("${P[@]}" -c "select to_regclass('test.results') is not null and not exists (select 1 from pg_roles where rolname in ('supabase_admin','supabase_auth_admin'))") == t ]]
requester=11000000-0000-0000-0000-000000000012
approver=11000000-0000-0000-0000-000000000011
entry=$("${P[@]}" -c "select id from public.time_entries where user_id='$requester' and work_date=public.org_today()")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Fixture-only change: prepare the same sheet for another pending review.
"${P[@]}" -c "update public.daily_timesheets set status='submitted', reviewed_at=null,
  edit_until=clock_timestamp()+interval '5 minutes', review_revision=gen_random_uuid()
  where user_id='$requester' and work_date=public.org_today();
  update public.time_entries set status='submitted' where id='$entry';"
old=$("${P[@]}" -c "select review_revision from public.daily_timesheets where user_id='$requester' and work_date=public.org_today()")

"${P[@]}" >"$tmp/edit" 2>&1 <<SQL &
begin;
select test.login('$requester');
set local role authenticated;
update public.time_entries set task='Concurrent edit' where id='$entry';
\! touch "$tmp/ready"
select pg_sleep(2);
commit;
SQL
worker=$!
for attempt in {1..50}; do [[ -f "$tmp/ready" ]] && break; sleep 0.05; done
[[ -f "$tmp/ready" ]] || { cat "$tmp/edit" >&2; wait "$worker"; exit 1; }
if "${P[@]}" >"$tmp/review" 2>&1 <<SQL
select test.login('$approver');
set role authenticated;
select public.decide_timesheet_day('$requester', public.org_today(), 'approved', '', '$old');
SQL
then
  echo 'FAIL Concurrent work edit was approved using the old revision.' >&2
  exit 1
fi
wait "$worker"
grep -q 'timesheet changed' "$tmp/review"
echo 'PASS 0011: a stale timesheet decision waits for the edit and is refused'

# An edit starts before its deadline but is held on the daily sheet row.
# Only a current wall-clock check after the wait can refuse it.
rm -f "$tmp/ready"
"${P[@]}" -c "update public.daily_timesheets set edit_until=clock_timestamp()+interval '4 seconds'
  where user_id='$requester' and work_date=public.org_today();"
"${P[@]}" >"$tmp/lock" 2>&1 <<SQL &
begin;
select id from public.daily_timesheets where user_id='$requester' and work_date=public.org_today() for update;
\! touch "$tmp/ready"
select pg_sleep(5);
commit;
SQL
worker=$!
for attempt in {1..50}; do [[ -f "$tmp/ready" ]] && break; sleep 0.05; done
[[ -f "$tmp/ready" ]] || { cat "$tmp/lock" >&2; wait "$worker"; exit 1; }
if "${P[@]}" >"$tmp/expired" 2>&1 <<SQL
select test.login('$requester');
set role authenticated;
update public.time_entries set task='Late edit' where id='$entry';
SQL
then
  echo 'FAIL Work was edited after its deadline.' >&2
  exit 1
fi
wait "$worker"
grep -q 'editing period.*ended' "$tmp/expired"
echo 'PASS 0011: edit that waits beyond the deadline is refused'

# A previously pending booking is approved while a work insert holds the lock.
# The eventual approval must observe the committed entry and open a conflict.
new_user=11000000-0000-0000-0000-000000000045
booking=11000000-0000-0000-0000-000000000046
"${P[@]}" -c "insert into auth.users(id,email) values ('$new_user','concurrent11@example.test');
  update public.profiles set manager_id='$approver' where id='$new_user';
  insert into public.project_members(project_id,employee_id) values ('11000000-0000-0000-0000-000000000021','$new_user');
  insert into public.employee_work_schedules(user_id,effective_from,work_days,day_start_min,break_start_min,break_end_min,day_end_min)
      values ('$new_user',public.org_today(),array[1,2,3,4,5,6,7],480,720,780,1020);
  insert into public.leave_requests(id,user_id,type,start_date,end_date,reason)
      values ('$booking','$new_user','unpaid',public.org_today(),public.org_today(),'Parallel QA');"
version=$("${P[@]}" -c "select review_revision from public.leave_requests where id='$booking'")
rm -f "$tmp/ready"
"${P[@]}" >"$tmp/work" 2>&1 <<SQL &
begin;
select test.login('$new_user');
set local role authenticated;
select test.qa_entry('Concurrent work','Entry during leave decision',0);
\! touch "$tmp/ready"
select pg_sleep(2);
commit;
SQL
worker=$!
for attempt in {1..50}; do [[ -f "$tmp/ready" ]] && break; sleep 0.05; done
[[ -f "$tmp/ready" ]] || { cat "$tmp/work" >&2; wait "$worker"; exit 1; }
"${P[@]}" >"$tmp/leave" 2>&1 <<SQL || { cat "$tmp/leave" >&2; exit 1; }
select test.login('$approver');
set role authenticated;
select public.decide_leave('$booking','approved','','$version');
SQL
wait "$worker"
[[ $("${P[@]}" -c "select count(*) from public.time_leave_conflicts where leave_request_id='$booking' and status='open'") == 1 ]]
echo 'PASS 0011: concurrent work and leave approval preserve the entry and open one conflict'
