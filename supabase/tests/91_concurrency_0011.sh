#!/bin/bash
# LOCAL TEST FILE — DO NOT RUN AGAINST SUPABASE.
# Two-session concurrency checks for UPDATE 0011 (run by run_local_tests.sh after
# 90_update_0011_qa_tests.sql, on the same throwaway database; fixture clock 2026-11-26).
#   C1  requester edits while the approver decides an older revision -> decision refused
#   C2  employee edits a submitted timesheet while the approver decides -> decision refused
#   C3  leave approval holds the per-employee lock; a concurrent overlapping entry waits,
#       then is refused (no silent overlap)
#   C4  an entry is being saved; a concurrent leave approval waits, then records the
#       overlap as an open conflict and the timesheet cannot be approved
#   C5  two pending requests race for the last day of an allowance -> one is refused
set -euo pipefail
: "${PSQL_DB:?PSQL_DB must name the temporary test database}"
case "${PGHOST:-localhost}" in localhost|127.0.0.1|::1|/*) ;; *) echo "Local PostgreSQL only." >&2; exit 1 ;; esac
Q=(psql -X -q -v ON_ERROR_STOP=1 -d "$PSQL_DB")
pass=0; fail=0
check() { if [[ "$2" == "ok" ]]; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1 :: $3"; fail=$((fail+1)); fi; }
as_w() { printf "select set_config('request.jwt.claim.sub', test.w('%s')::text, false); set role authenticated;\n" "$1"; }
out1=$(mktemp); out2=$(mktemp)
trap 'rm -f "$out1" "$out2"' EXIT

# fixture: two fresh employees under the 0011 Manager (b7), members of PRJ10
"${Q[@]}" >/dev/null <<'SQL'
insert into auth.users(id, email, raw_user_meta_data) values
 (test.w('c7'), 'conc1@u10.test', '{"full_name":"Cy Conc11"}'),
 (test.w('c8'), 'conc2@u10.test', '{"full_name":"Cal Conc11"}');
select public.operator_set_role(test.w('c7'), 'employee', test.w('b7')), public.operator_set_role(test.w('c8'), 'employee', test.w('b7'));
insert into public.project_members(project_id, employee_id) values
 ('10000000-0000-0000-0000-0000000001f1', test.w('c7')), ('10000000-0000-0000-0000-0000000001f1', test.w('c8'));
SQL

# ---- C1: edit commits first; the approval of the old revision waits on the row lock, then is refused
id=$("${Q[@]}" -tA <<SQL | tail -1
select set_config('request.jwt.claim.sub', test.w('c7')::text, false); set role authenticated;
select test.req11('annual', test.d11(20), test.d11(20));
reset role; select test.lv10(test.w('c7'), test.d11(20));
SQL
)
rev=$("${Q[@]}" -tA -c "select test.rev('$id')")
{ as_w c7; echo "begin; update public.leave_requests set reason = 'changed while open' where id = '$id'; select pg_sleep(2); commit;"; } | "${Q[@]}" >"$out1" 2>&1 &
p1=$!; sleep 0.7
{ as_w b7; echo "select public.decide_leave('$id', 'approved', '', $rev);"; } | "${Q[@]}" >"$out2" 2>&1 || true
wait $p1
st=$("${Q[@]}" -tA -c "select status || '|' || revision from public.leave_requests where id = '$id'")
if grep -q "edited by the requester" "$out2" && [[ "$st" == "pending|$((rev+1))" ]]; then check "C1 A decision on the revision that was just edited is refused" ok
else check "C1 A decision on the revision that was just edited is refused" bad "$(cat "$out2") / $st"; fi

# ---- C2: timesheet edit commits first; approval of the opened revision is refused
"${Q[@]}" >/dev/null <<'SQL'
select set_config('request.jwt.claim.sub', test.w('c8')::text, false); set role authenticated;
select test.log11('13:00', '15:00');
select public.submit_timesheet_day(public.org_today());
SQL
trev=$("${Q[@]}" -tA -c "select test.tsrev(test.w('c8'), public.org_today())")
{ as_w c8; echo "begin; update public.time_entries set task = 'edited during review' where id = test.entry11(test.w('c8')); select pg_sleep(2); commit;"; } | "${Q[@]}" >"$out1" 2>&1 &
p1=$!; sleep 0.7
{ as_w b7; echo "select public.decide_timesheet_day(test.w('c8'), public.org_today(), 'approved', '', $trev);"; } | "${Q[@]}" >"$out2" 2>&1 || true
wait $p1
st=$("${Q[@]}" -tA -c "select status from public.daily_timesheets where user_id = test.w('c8') and work_date = public.org_today()")
if grep -q "changed by the employee" "$out2" && [[ "$st" == "submitted" ]]; then check "C2 A timesheet approval racing an entry edit is refused" ok
else check "C2 A timesheet approval racing an entry edit is refused" bad "$(cat "$out2") / $st"; fi

# ---- C3: leave approval first (holds the work/leave lock); overlapping entry waits, then is refused
"${Q[@]}" >/dev/null <<'SQL'
select set_config('request.jwt.claim.sub', test.w('c7')::text, false); set role authenticated;
select test.req11('annual', public.org_today(), public.org_today(), 'AM');
SQL
lid=$("${Q[@]}" -tA -c "select test.lv10(test.w('c7'), public.org_today())")
lrev=$("${Q[@]}" -tA -c "select test.rev('$lid')")
{ as_w b7; echo "begin; select public.decide_leave('$lid', 'approved', '', $lrev); select pg_sleep(2); commit;"; } | "${Q[@]}" >"$out1" 2>&1 &
p1=$!; sleep 0.7
{ as_w c7; echo "select test.log11('09:00', '11:00');"; } | "${Q[@]}" >"$out2" 2>&1 || true
wait $p1
n=$("${Q[@]}" -tA -c "select count(*) from public.time_entries where user_id = test.w('c7') and work_date = public.org_today()")
if grep -q "overlaps that leave" "$out2" && [[ "$n" == 0 ]]; then check "C3 An entry racing a leave approval waits and is refused" ok
else check "C3 An entry racing a leave approval waits and is refused" bad "$(cat "$out2") / entries=$n"; fi

# ---- C4: entry save first; the leave approval waits, then detects the overlap
"${Q[@]}" >/dev/null <<'SQL'
insert into auth.users(id, email, raw_user_meta_data) values (test.w('c9'), 'conc3@u10.test', '{"full_name":"Coy Conc11"}');
select public.operator_set_role(test.w('c9'), 'employee', test.w('b7'));
insert into public.project_members(project_id, employee_id) values ('10000000-0000-0000-0000-0000000001f1', test.w('c9'));
select set_config('request.jwt.claim.sub', test.w('c9')::text, false); set role authenticated;
select test.req11('annual', public.org_today(), public.org_today(), 'AM');
SQL
lid=$("${Q[@]}" -tA -c "select test.lv10(test.w('c9'), public.org_today())")
lrev=$("${Q[@]}" -tA -c "select test.rev('$lid')")
{ as_w c9; echo "begin; select test.log11('09:00', '11:00'); select pg_sleep(2); commit;"; } | "${Q[@]}" >"$out1" 2>&1 &
p1=$!; sleep 0.7
{ as_w b7; echo "select public.decide_leave('$lid', 'approved', '', $lrev);"; } | "${Q[@]}" >"$out2" 2>&1 || true
wait $p1 || true
c=$("${Q[@]}" -tA -c "select count(*) from public.time_leave_conflicts where user_id = test.w('c9') and work_date = public.org_today() and status = 'open'")
"${Q[@]}" >/dev/null <<'SQL'
select set_config('request.jwt.claim.sub', test.w('c9')::text, false); set role authenticated;
select public.submit_timesheet_day(public.org_today());
SQL
{ as_w b7; echo "select public.decide_timesheet_day(test.w('c9'), public.org_today(), 'approved', '', test.tsrev(test.w('c9'), public.org_today()));"; } | "${Q[@]}" >"$out2" 2>&1 || true
if [[ "$c" == 1 ]] && grep -q "overlaps approved leave" "$out2"; then check "C4 A leave approval racing an entry records the overlap; the timesheet cannot be approved" ok
else check "C4 A leave approval racing an entry records the overlap; the timesheet cannot be approved" bad "conflicts=$c; $(cat "$out2")"; fi

# ---- C5: two submissions race for the last casual day (allowance 5)
"${Q[@]}" >/dev/null <<'SQL'
select set_config('request.jwt.claim.sub', test.w('c7')::text, false); set role authenticated;
select test.req11('casual', test.d11(21), test.d11(21) + 3);   -- 4 of 5 days
SQL
{ as_w c7; echo "begin; select test.req11('casual', test.d11(22), test.d11(22)); select pg_sleep(2); commit;"; } | "${Q[@]}" >"$out1" 2>&1 &
p1=$!; sleep 0.7
{ as_w c7; echo "select test.req11('casual', test.d11(23), test.d11(23));"; } | "${Q[@]}" >"$out2" 2>&1 || true
wait $p1 || true
n=$("${Q[@]}" -tA -c "select sum(days) from public.leave_requests where user_id = test.w('c7') and type = 'casual' and status = 'pending'")
if [[ "$n" == "5.0" ]] && grep -q "Not enough casual leave" "$out2"; then check "C5 Racing submissions cannot exceed the allowance" ok
else check "C5 Racing submissions cannot exceed the allowance" bad "pending=$n; $(cat "$out2")"; fi

echo "===== UPDATE 0011 CONCURRENCY: $pass passed, $fail failed ====="
[[ $fail -eq 0 ]]
