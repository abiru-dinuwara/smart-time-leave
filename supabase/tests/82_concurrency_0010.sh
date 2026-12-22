#!/bin/bash
# LOCAL TEST FILE — DO NOT RUN AGAINST SUPABASE.
# Two-session concurrency checks for UPDATE 0010 (run by run_local_tests.sh after
# 80_update_0010_admin_leave_tests.sql, on the same throwaway database).
#   67a  approver decides while the requester edits  -> the edit is refused (0 rows)
#   67b  requester edits while a stale approval waits -> the approval is refused
#   17c  two admins deactivate each other at once     -> one is refused (an admin remains)
set -euo pipefail
: "${PSQL_DB:?PSQL_DB must name the temporary test database}"
case "${PGHOST:-localhost}" in localhost|127.0.0.1|::1|/*) ;; *) echo "Local PostgreSQL only." >&2; exit 1 ;; esac
Q=(psql -X -q -v ON_ERROR_STOP=1 -d "$PSQL_DB")
pass=0; fail=0
check() { if [[ "$2" == "ok" ]]; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1 :: $3"; fail=$((fail+1)); fi; }
as_user() { printf "select set_config('request.jwt.claim.sub', test.v('%s')::text, false); set role authenticated;\n" "$1"; }

# fixture: a fresh pending request from e1 on a free Monday
new_request() {
  "${Q[@]}" -tA <<SQL
select set_config('request.jwt.claim.sub', test.v('e1')::text, false);
set role authenticated;
select test.req10('unpaid', test.d10($1), test.d10($1));
reset role;
select test.lv10(test.v('e1'), test.d10($1));
SQL
}

# ---- 67a: decision first, edit waits on the row lock, then finds nothing to edit
id=$(new_request 20 | tail -1)
out1=$(mktemp); out2=$(mktemp)
{ as_user b1; echo "begin; select public.decide_leave('$id', 'approved'); select pg_sleep(2); commit;"; } | "${Q[@]}" >"$out1" 2>&1 &
p1=$!
sleep 0.7
{ as_user e1; echo "\\echo ROWS"; echo "with u as (update public.leave_requests set reason = 'edited late' where id = '$id' returning 1) select count(*) from u;"; } | "${Q[@]}" -tA >"$out2" 2>&1 || true
wait $p1
status=$("${Q[@]}" -tA -c "select status || '|' || reason from public.leave_requests where id = '$id'")
if grep -qx 0 "$out2" && [[ "$status" == approved\|Private* ]]; then check "67a Concurrent approval wins; the waiting edit changes nothing" ok
else check "67a Concurrent approval wins; the waiting edit changes nothing" bad "$(cat "$out2") / $status"; fi

# ---- 67b: edit first, the approval (with what the approver saw) waits, then is refused
id=$(new_request 21 | tail -1)
seen=$("${Q[@]}" -tA -c "select test.expected('$id')")
{ as_user e1; echo "begin; update public.leave_requests set reason = 'changed while open' where id = '$id'; select pg_sleep(2); commit;"; } | "${Q[@]}" >"$out1" 2>&1 &
p1=$!
sleep 0.7
{ as_user b1; echo "select public.decide_leave('$id', 'approved', '', '$seen'::jsonb);"; } | "${Q[@]}" >"$out2" 2>&1 || true
wait $p1
status=$("${Q[@]}" -tA -c "select status || '|' || reason from public.leave_requests where id = '$id'")
if grep -q "edited by the requester" "$out2" && [[ "$status" == "pending|changed while open" ]]; then check "67b A stale approval waiting on a concurrent edit is refused" ok
else check "67b A stale approval waiting on a concurrent edit is refused" bad "$(cat "$out2") / $status"; fi

# ---- 17c: the two remaining active admins deactivate each other simultaneously
"${Q[@]}" -c "update public.profiles set active = true where id = test.v('a2')" >/dev/null
{ as_user a1; echo "begin; update public.profiles set active = false where id = test.v('a2'); select pg_sleep(2); commit;"; } | "${Q[@]}" >"$out1" 2>&1 &
p1=$!
sleep 0.7
{ as_user a2; echo "update public.profiles set active = false where id = test.v('a1');"; } | "${Q[@]}" >"$out2" 2>&1 || true
wait $p1 || true
admins=$("${Q[@]}" -tA -c "select count(*) from public.profiles where role = 'admin' and active")
if [[ "$admins" -ge 1 ]] && grep -q "At least one active System Administrator" "$out2"; then check "17c Simultaneous deactivation cannot remove every admin" ok
else check "17c Simultaneous deactivation cannot remove every admin" bad "admins=$admins; $(cat "$out2")"; fi
"${Q[@]}" -c "update public.profiles set active = true where id = test.v('a2')" >/dev/null

rm -f "$out1" "$out2"
echo "===== UPDATE 0010 CONCURRENCY: $pass passed, $fail failed ====="
[[ $fail -eq 0 ]]
