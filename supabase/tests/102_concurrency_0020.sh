#!/bin/bash
# LOCAL TEST FILE — DO NOT RUN AGAINST SUPABASE.
# Two-session concurrency checks for UPDATE 0020 (run by run_local_tests.sh after
# 102_update_0020_tests.sql, on the same throwaway database).
#   J1  two sessions import (sync) the same Jira worklog at the same moment -> exactly one suggestion row
#   J2  two sessions accept the SAME Jira suggestion at the same moment -> exactly one entry, one wins
#   J3  a Jira worklog and a Google meeting overlapping, accepted at once -> never both accepted
#   J4  two sessions create the same Jira project mapping at once -> exactly one mapping
set -euo pipefail
: "${PSQL_DB:?PSQL_DB must name the temporary test database}"
case "${PGHOST:-localhost}" in localhost|127.0.0.1|::1|/*) ;; *) echo "Local PostgreSQL only." >&2; exit 1 ;; esac
Q=(psql -X -q -v ON_ERROR_STOP=1 -d "$PSQL_DB")
pass=0; fail=0
check() { if [[ "$2" == "ok" ]]; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1 :: $3"; fail=$((fail+1)); fi; }
out1=$(mktemp); out2=$(mktemp)
trap 'rm -f "$out1" "$out2"' EXIT
E=20200000-0000-0000-0000-0000000000e3   # e3: member of U20A, accepted one worklog and one meeting in the main suite
PM=20200000-0000-0000-0000-0000000000d1

"${Q[@]}" >/dev/null <<SQL
delete from public.time_entries where user_id = '$E';
delete from public.timesheet_suggestions where user_id = '$E';
select public.integration_connection_save('$E', 'jira', 'emp3@corp.test', 'acc-e3', 'read:jira-work', 'a', 'r', now() + interval '1 hour',
  '[{"id":"site-1","name":"Corp","url":"https://corp.atlassian.net"}]'::jsonb);
SQL
P=$("${Q[@]}" -tA -c "select id from public.projects where code = 'U20A'")
as_e() { printf "select set_config('request.jwt.claim.sub', '%s', false); set role authenticated;\n" "$E"; }
syncq() { printf "set role service_role; select public.sync_jira_suggestions('%s', 'site-1', public.org_today(), '%s'::jsonb);\n" "$E" "$1"; }

# ---- J1
ITEMS='[{"external_id":"worklog:j1","kind":"worklog","issue_key":"RACE-1","jira_project_key":"RACE","title":"Race","task":"RACE-1","description":"d","start_time":"13:00","end_time":"14:00"}]'
{ syncq "$ITEMS"; } | "${Q[@]}" >"$out1" 2>&1 &
p1=$!
{ syncq "$ITEMS"; } | "${Q[@]}" >"$out2" 2>&1 || true
wait $p1 || true
n=$("${Q[@]}" -tA -c "select count(*) from public.timesheet_suggestions where user_id = '$E' and external_event_id = 'worklog:j1'")
if [[ "$n" == "1" ]]; then check "J1 Two simultaneous imports of one Jira worklog leave exactly one suggestion" ok; else check "J1 Two simultaneous imports of one Jira worklog leave exactly one suggestion" bad "rows=$n $(cat "$out1" "$out2")"; fi

# ---- J2
"${Q[@]}" >/dev/null <<SQL
set role service_role;
select public.sync_jira_suggestions('$E', 'site-1', public.org_today(), '[{"external_id":"worklog:j1","kind":"worklog","issue_key":"RACE-1","jira_project_key":"RACE","title":"Race","task":"RACE-1","description":"d","start_time":"13:00","end_time":"14:00"},{"external_id":"worklog:j2","kind":"worklog","issue_key":"DBL-1","jira_project_key":"DBL","title":"Double click","task":"DBL-1","description":"d","start_time":"15:00","end_time":"16:00"}]'::jsonb);
SQL
SID=$("${Q[@]}" -tA -c "select id from public.timesheet_suggestions where user_id = '$E' and external_event_id = 'worklog:j2'")
acc="select public.accept_timesheet_suggestion('$SID', '$P', 'DBL-1', 'd', '15:00', '16:00', 0, null);"
{ as_e; echo "begin; $acc select pg_sleep(1.5); commit;"; } | "${Q[@]}" >"$out1" 2>&1 &
p1=$!; sleep 0.5
{ as_e; echo "$acc"; } | "${Q[@]}" >"$out2" 2>&1 || true
wait $p1 || true
n=$("${Q[@]}" -tA -c "select count(*) from public.time_entries where user_id = '$E' and task = 'DBL-1'")
st=$("${Q[@]}" -tA -c "select status from public.timesheet_suggestions where id = '$SID'")
if [[ "$n" == "1" && "$st" == "accepted" ]] && grep -q "SUGGESTION_ACCEPTED" "$out2"; then check "J2 Accepting the same Jira suggestion twice at once creates exactly one entry" ok
else check "J2 Accepting the same Jira suggestion twice at once creates exactly one entry" bad "entries=$n status=$st / $(cat "$out1" "$out2")"; fi

# ---- J3: a Jira worklog 17:00-18:00 and a Google meeting 17:30-18:30
"${Q[@]}" >/dev/null <<SQL
select public.calendar_connection_save('$E', 'google_calendar', 'emp3@gmail.test', 's3', '', 'a', 'r', now() + interval '1 hour');
set role service_role;
select public.sync_jira_suggestions('$E', 'site-1', public.org_today(), '[{"external_id":"worklog:j1","kind":"worklog","issue_key":"RACE-1","jira_project_key":"RACE","title":"Race","task":"RACE-1","description":"d","start_time":"13:00","end_time":"14:00"},{"external_id":"worklog:j2","kind":"worklog","issue_key":"DBL-1","jira_project_key":"DBL","title":"Double click","task":"DBL-1","description":"d","start_time":"15:00","end_time":"16:00"},{"external_id":"worklog:j3","kind":"worklog","issue_key":"OV-1","jira_project_key":"OV","title":"Jira side","task":"OV-1","description":"d","start_time":"17:00","end_time":"18:00"}]'::jsonb);
select public.sync_timesheet_suggestions('$E', 'google_calendar', 'emp3@gmail.test', public.org_today(), '[{"external_id":"g-j3","title":"Meeting","project_id":"$P","candidates":[],"task":"Meeting","description":"d","start_time":"17:30","end_time":"18:30","response":"accepted"}]'::jsonb);
SQL
A=$("${Q[@]}" -tA -c "select id from public.timesheet_suggestions where user_id = '$E' and external_event_id = 'worklog:j3'")
B=$("${Q[@]}" -tA -c "select id from public.timesheet_suggestions where user_id = '$E' and external_event_id = 'g-j3'")
{ as_e; echo "select public.accept_timesheet_suggestion('$A', '$P', 'OV-1', 'd', '17:00', '18:00', 0, null);"; } | "${Q[@]}" >"$out1" 2>&1 || true
{ as_e; echo "select public.accept_timesheet_suggestion('$B', '$P', 'Meeting', 'd', '17:30', '18:30', 0, null);"; } | "${Q[@]}" >"$out2" 2>&1 || true
n=$("${Q[@]}" -tA -c "select count(*) from public.time_entries where user_id = '$E' and task in ('OV-1','Meeting')")
if [[ "$n" == "0" ]] && grep -q "SUGGESTION_OVERLAP_SUGGESTION" "$out1" && grep -q "SUGGESTION_OVERLAP_SUGGESTION" "$out2"; then check "J3 A Jira worklog and a Google meeting that overlap must be resolved first: neither is silently accepted" ok
else check "J3 A Jira worklog and a Google meeting that overlap must be resolved first: neither is silently accepted" bad "entries=$n / $(cat "$out1" "$out2")"; fi
{ as_e; echo "select public.dismiss_timesheet_suggestion('$B'); select public.accept_timesheet_suggestion('$A', '$P', 'OV-1', 'd', '17:00', '18:00', 0, null);"; } | "${Q[@]}" >"$out1" 2>&1 || true
n=$("${Q[@]}" -tA -c "select count(*) from public.time_entries where user_id = '$E' and task = 'OV-1'")
if [[ "$n" == "1" ]]; then check "J3 After the meeting is dismissed the worklog can be accepted" ok; else check "J3 After the meeting is dismissed the worklog can be accepted" bad "$(cat "$out1")"; fi

# ---- J4: the same mapping created by two sessions at once
as_pm() { printf "select set_config('request.jwt.claim.sub', '%s', false); set role authenticated;\n" "$PM"; }
"${Q[@]}" >/dev/null <<SQL
select public.integration_connection_save('$PM', 'jira', 'pm1@corp.test', 'acc-d1', 'read:jira-work', 'a', 'r', now() + interval '1 hour',
  '[{"id":"site-1","name":"Corp","url":"https://corp.atlassian.net"}]'::jsonb);
SQL
map="select public.set_jira_project_mapping('$P', 'site-1', 'RACEMAP');"
{ as_pm; echo "begin; $map select pg_sleep(1.5); commit;"; } | "${Q[@]}" >"$out1" 2>&1 &
p1=$!; sleep 0.5
{ as_pm; echo "$map"; } | "${Q[@]}" >"$out2" 2>&1 || true
wait $p1 || true
n=$("${Q[@]}" -tA -c "select count(*) from public.jira_project_mappings where jira_project_key = 'RACEMAP' and site_id = 'site-1'")
if [[ "$n" == "1" ]] && grep -Eq "JIRA_MAPPING_EXISTS|JIRA_MAPPING_CONFLICT|duplicate" "$out2" "$out1"; then check "J4 Two simultaneous identical mappings leave exactly one" ok
else check "J4 Two simultaneous identical mappings leave exactly one" bad "rows=$n $(cat "$out1" "$out2")"; fi

"${Q[@]}" >/dev/null <<SQL
delete from public.time_entries where user_id = '$E';
delete from public.jira_project_mappings where jira_project_key = 'RACEMAP';
SQL
echo "concurrency 0020: $pass passed, $fail failed"
[[ "$fail" == "0" ]]
