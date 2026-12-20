#!/bin/bash
# LOCAL TEST FILE — DO NOT RUN AGAINST SUPABASE.
# Two-session concurrency checks for UPDATE 0022 (run by run_local_tests.sh after
# 104_update_0022_tests.sql, on the same throwaway database).
#   C1  two workers claim at the same moment      -> each day is handed out exactly once
#   C2  two sessions approve + enqueue at once    -> exactly one job row per leave day
#   C3  a job abandoned by a crashed worker       -> picked up again after the lock ages out
#   C4  approval and "switch the feature on" race -> still exactly one job row, no duplicate event
set -euo pipefail
: "${PSQL_DB:?PSQL_DB must name the temporary test database}"
case "${PGHOST:-localhost}" in localhost|127.0.0.1|::1|/*) ;; *) echo "Local PostgreSQL only." >&2; exit 1 ;; esac
Q=(psql -X -q -v ON_ERROR_STOP=1 -d "$PSQL_DB")
pass=0; fail=0
check() { if [[ "$2" == "ok" ]]; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1 :: $3"; fail=$((fail+1)); fi; }
out1=$(mktemp); out2=$(mktemp)
trap 'rm -f "$out1" "$out2"' EXIT
E=22000000-0000-0000-0000-0000000000e2    # e2: connected in the main suite, nothing synced yet
L=22000000-0000-0000-0000-0000000000bb    # a leave request created here

"${Q[@]}" >/dev/null <<SQL
select public.calendar_connection_save('$E', 'google_calendar', 'two@u22.test', 'sub-2',
  'openid email https://www.googleapis.com/auth/calendar.events.readonly https://www.googleapis.com/auth/calendar.events.owned',
  'v1.a.2', 'v1.r.2', now() + interval '1 hour');
select public.calendar_leave_write_set('$E', 'google_calendar', true, true);
insert into public.leave_requests(id, user_id, type, start_date, end_date, half, reason, status, days)
values ('$L', '$E', 'annual', public.org_today() + 30, public.org_today() + 32, 'none', 'race', 'approved', 3)
on conflict (id) do nothing;
SQL

# ---- C2: two sessions run the leave -> absence sync of the same approved leave at the same moment
{ printf "select public.sync_leave_time_records('%s', false);\n" "$L"; } | "${Q[@]}" >"$out1" 2>&1 &
p1=$!
{ printf "select public.sync_leave_time_records('%s', false);\n" "$L"; } | "${Q[@]}" >"$out2" 2>&1 || true
wait $p1 || true
n=$("${Q[@]}" -tA -c "select count(*) from public.leave_calendar_events where leave_request_id = '$L'")
d=$("${Q[@]}" -tA -c "select count(distinct work_date) from public.leave_calendar_events where leave_request_id = '$L'")
if [[ "$n" == "$d" && "$n" != "0" ]]; then check "C2 Two simultaneous leave syncs leave one calendar job per day" ok
else check "C2 Two simultaneous leave syncs leave one calendar job per day" bad "rows=$n days=$d $(cat "$out1" "$out2")"; fi

# ---- C1: two workers claim at the same moment
claim() { printf "set role service_role; select id from public.leave_calendar_claim(50, '%s');\n" "$E"; }
{ claim; } | "${Q[@]}" -tA >"$out1" 2>&1 &
p1=$!
{ claim; } | "${Q[@]}" -tA >"$out2" 2>&1 || true
wait $p1 || true
ids=$(grep -E '^[0-9a-f-]{36}$' "$out1" "$out2" | sed 's/.*://' | sort)
total=$(echo "$ids" | grep -c . || true)
uniq=$(echo "$ids" | sort -u | grep -c . || true)
if [[ "$total" == "$uniq" && "$total" != "0" ]]; then check "C1 Two workers claiming at once never get the same day twice" ok
else check "C1 Two workers claiming at once never get the same day twice" bad "claimed=$total distinct=$uniq"; fi

# ---- C3: a worker that died mid-job (left the row 'working') is recovered, not stuck
"${Q[@]}" >/dev/null -c "update public.leave_calendar_events set sync_status = 'working', locked_at = now() - interval '30 minutes' where leave_request_id = '$L'"
n=$("${Q[@]}" -tA -c "set role service_role; select count(*) from public.leave_calendar_claim(50, '$E')")
if [[ "$n" == "$d" ]]; then check "C3 Days abandoned by a crashed worker are claimed again" ok
else check "C3 Days abandoned by a crashed worker are claimed again" bad "reclaimed=$n expected=$d"; fi

# ---- C4: switching the feature on while the same leave is being synced
"${Q[@]}" >/dev/null <<SQL
update public.leave_calendar_events set sync_status = 'synced', google_event_id = 'ev-' || work_date, desired_state = 'present',
       locked_at = null, next_attempt_at = null where leave_request_id = '$L';
SQL
{ printf "select set_config('request.jwt.claim.sub','%s',false); set role authenticated; select public.set_leave_calendar_sync(true);\n" "$E"; } | "${Q[@]}" >"$out1" 2>&1 &
p1=$!
{ printf "select public.sync_leave_time_records('%s', false);\n" "$L"; } | "${Q[@]}" >"$out2" 2>&1 || true
wait $p1 || true
n=$("${Q[@]}" -tA -c "select count(*) from public.leave_calendar_events where leave_request_id = '$L'")
ev=$("${Q[@]}" -tA -c "select count(distinct google_event_id) from public.leave_calendar_events where leave_request_id = '$L'")
if [[ "$n" == "$d" && "$ev" == "$d" ]]; then check "C4 Switching the feature on during a sync creates no second event" ok
else check "C4 Switching the feature on during a sync creates no second event" bad "rows=$n events=$ev expected=$d $(cat "$out1" "$out2")"; fi

echo "0022 concurrency: $pass passed, $fail failed"
[[ "$fail" == "0" ]]
