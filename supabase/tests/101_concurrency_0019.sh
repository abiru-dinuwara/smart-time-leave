#!/bin/bash
# LOCAL TEST FILE — DO NOT RUN AGAINST SUPABASE.
# Two-session concurrency checks for UPDATE 0019 (run by run_local_tests.sh after
# 101_update_0019_tests.sql, on the same throwaway database).
#   K1  two sessions accept the SAME suggestion at the same moment -> exactly one entry, one wins
#   K2  two sessions import (sync) the same meeting at the same moment -> exactly one suggestion row
#   K3  accepting while a second session accepts an OVERLAPPING suggestion -> hours are never counted twice
set -euo pipefail
: "${PSQL_DB:?PSQL_DB must name the temporary test database}"
case "${PGHOST:-localhost}" in localhost|127.0.0.1|::1|/*) ;; *) echo "Local PostgreSQL only." >&2; exit 1 ;; esac
Q=(psql -X -q -v ON_ERROR_STOP=1 -d "$PSQL_DB")
pass=0; fail=0
check() { if [[ "$2" == "ok" ]]; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1 :: $3"; fail=$((fail+1)); fi; }
out1=$(mktemp); out2=$(mktemp)
trap 'rm -f "$out1" "$out2"' EXIT
E=0e000000-0000-0000-0000-0000000000e4   # e4: member of U19A, no Google connection yet, one manual entry from the main suite

"${Q[@]}" >/dev/null <<SQL
delete from public.time_entries where user_id = '$E' and task <> 'Manual';
-- Since 0026 a suggestion can only be accepted into a draft day; clear the submitted day left by the main suite.
delete from public.daily_timesheets where user_id = '$E' and work_date = public.org_today() and status <> 'draft';
select public.calendar_connection_save('$E', 'google_calendar', 'emp4@gmail.test', 's4', '', 'a', 'r', now() + interval '1 hour');
SQL
as_e() { printf "select set_config('request.jwt.claim.sub', '%s', false); set role authenticated;\n" "$E"; }
syncq() { printf "set role service_role; select public.sync_timesheet_suggestions('%s', 'google_calendar', 'emp4@gmail.test', public.org_today(), '%s'::jsonb);\n" "$E" "$1"; }

# ---- K2: the same meeting imported by two sessions at once
ITEMS='[{"external_id":"k2-a","title":"Race meeting","project_id":null,"candidates":[],"task":"Race","description":"d","start_time":"13:00","end_time":"14:00","response":"accepted"}]'
{ syncq "$ITEMS"; } | "${Q[@]}" >"$out1" 2>&1 &
p1=$!
{ syncq "$ITEMS"; } | "${Q[@]}" >"$out2" 2>&1 || true
wait $p1 || true
n=$("${Q[@]}" -tA -c "select count(*) from public.timesheet_suggestions where user_id = '$E' and external_event_id = 'k2-a'")
if [[ "$n" == "1" ]]; then check "K2 Two simultaneous imports of one meeting leave exactly one suggestion" ok; else check "K2 Two simultaneous imports of one meeting leave exactly one suggestion" bad "rows=$n $(cat "$out1" "$out2")"; fi

# ---- K1: the same suggestion accepted twice at the same moment
P=$("${Q[@]}" -tA -c "select id from public.projects where code = 'U19A'")
"${Q[@]}" >/dev/null <<SQL
set role service_role;
select public.sync_timesheet_suggestions('$E', 'google_calendar', 'emp4@gmail.test', public.org_today(), '[{"external_id":"k1-a","title":"Double click","project_id":"$P","candidates":[],"task":"Double click","description":"d","start_time":"15:00","end_time":"16:00","response":"accepted"},{"external_id":"k2-a","title":"Race meeting","project_id":null,"candidates":[],"task":"Race","description":"d","start_time":"13:00","end_time":"14:00","response":"accepted"}]'::jsonb);
SQL
SID=$("${Q[@]}" -tA -c "select id from public.timesheet_suggestions where user_id = '$E' and external_event_id = 'k1-a'")
acc="select public.accept_timesheet_suggestion('$SID', '$P', 'Double click', 'd', '15:00', '16:00', 0, null);"
{ as_e; echo "begin; $acc select pg_sleep(1.5); commit;"; } | "${Q[@]}" >"$out1" 2>&1 &
p1=$!; sleep 0.5
{ as_e; echo "$acc"; } | "${Q[@]}" >"$out2" 2>&1 || true
wait $p1 || true
n=$("${Q[@]}" -tA -c "select count(*) from public.time_entries where user_id = '$E' and task = 'Double click'")
st=$("${Q[@]}" -tA -c "select status from public.timesheet_suggestions where id = '$SID'")
if [[ "$n" == "1" && "$st" == "accepted" ]] && grep -q "SUGGESTION_ACCEPTED" "$out2"; then check "K1 Accepting the same suggestion twice at once creates exactly one entry" ok
else check "K1 Accepting the same suggestion twice at once creates exactly one entry" bad "entries=$n status=$st / $(cat "$out1" "$out2")"; fi

# ---- K3: two overlapping pending suggestions accepted at the same moment
"${Q[@]}" >/dev/null <<SQL
set role service_role;
select public.sync_timesheet_suggestions('$E', 'google_calendar', 'emp4@gmail.test', public.org_today(), '[{"external_id":"k3-a","title":"First","project_id":"$P","candidates":[],"task":"First","description":"d","start_time":"17:00","end_time":"18:00","response":"accepted"},{"external_id":"k3-b","title":"Second","project_id":"$P","candidates":[],"task":"Second","description":"d","start_time":"17:30","end_time":"18:30","response":"accepted"}]'::jsonb);
SQL
A=$("${Q[@]}" -tA -c "select id from public.timesheet_suggestions where user_id = '$E' and external_event_id = 'k3-a'")
B=$("${Q[@]}" -tA -c "select id from public.timesheet_suggestions where user_id = '$E' and external_event_id = 'k3-b'")
# both are refused while each other is pending; after the first is dismissed the second works
{ as_e; echo "select public.accept_timesheet_suggestion('$A', '$P', 'First', 'd', '17:00', '18:00', 0, null);"; } | "${Q[@]}" >"$out1" 2>&1 || true
{ as_e; echo "select public.accept_timesheet_suggestion('$B', '$P', 'Second', 'd', '17:30', '18:30', 0, null);"; } | "${Q[@]}" >"$out2" 2>&1 || true
n=$("${Q[@]}" -tA -c "select count(*) from public.time_entries where user_id = '$E' and task in ('First','Second')")
if [[ "$n" == "0" ]] && grep -q "SUGGESTION_OVERLAP_SUGGESTION" "$out1" && grep -q "SUGGESTION_OVERLAP_SUGGESTION" "$out2"; then check "K3 Overlapping suggestions must be resolved first: neither is silently accepted" ok
else check "K3 Overlapping suggestions must be resolved first: neither is silently accepted" bad "entries=$n / $(cat "$out1" "$out2")"; fi
{ as_e; echo "select public.dismiss_timesheet_suggestion('$A'); select public.accept_timesheet_suggestion('$B', '$P', 'Second', 'd', '17:30', '18:30', 0, null);"; } | "${Q[@]}" >"$out1" 2>&1 || true
n=$("${Q[@]}" -tA -c "select count(*) from public.time_entries where user_id = '$E' and task = 'Second'")
if [[ "$n" == "1" ]]; then check "K3 After one is dismissed the other can be accepted" ok; else check "K3 After one is dismissed the other can be accepted" bad "$(cat "$out1")"; fi

"${Q[@]}" >/dev/null <<SQL
delete from public.time_entries where user_id = '$E' and task in ('Double click','Second');
SQL
echo "concurrency 0019: $pass passed, $fail failed"
[[ "$fail" == "0" ]]
