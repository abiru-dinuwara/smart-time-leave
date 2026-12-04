#!/bin/bash
# Runs the role/permission test suite against a THROWAWAY local PostgreSQL 15+.
# This runner creates and drops its own temporary database.
#
#   PGHOST=/tmp PGPORT=5432 PGUSER=postgres ./supabase/tests/run_local_tests.sh
#
set -euo pipefail
cd "$(dirname "$0")"
M=../migrations
P=(psql -X -v ON_ERROR_STOP=1 -q)
test_db="stl_test_${BASHPID}_${RANDOM}"
case "${PGHOST:-localhost}" in
  localhost|127.0.0.1|::1|/*) ;;
  *) echo "Use a local PostgreSQL connection for this test suite." >&2; exit 1 ;;
esac
if [[ -n "${PGSERVICE:-}" || -n "${PGHOSTADDR:-}" ]]; then
  echo "Unset PGSERVICE and PGHOSTADDR for this test suite." >&2
  exit 1
fi
"${P[@]}" -d postgres -c "create database $test_db"
trap '"${P[@]}" -d postgres -c "drop database $test_db"' EXIT
D=("${P[@]}" -d "$test_db")
"${D[@]}" -f 00_supabase_stub.sql     # minimal auth schema + roles, like Supabase
"${D[@]}" -f "$M/0001_schema.sql"
"${D[@]}" -f "$M/0002_security.sql"
"${D[@]}" -f 10_seed_legacy.sql
"${D[@]}" -f "$M/0003_daily_timesheet_leave_workflow.sql"
"${D[@]}" -f "$M/0004_leave_without_manager.sql"
"${D[@]}" -f 20_seed_after_0004.sql
"${D[@]}" -f "$M/0005_role_routing_history_projects.sql"
"${D[@]}" -f 30_test_helpers.sql
"${D[@]}" -f 40_role_tests.sql       # 0005 baseline regression (pure 0005 schema)

# ---- UPDATE 0006 -----------------------------------------------------------
# Apply 0006 ON TOP of the populated 0005 database (realistic upgrade), then run
# the 0006 feature/security suite. This proves the upgrade preserves 0005 data
# and back-fills correctly, and exercises every new 0006 behaviour.
"${D[@]}" -c "update public.org_settings set hours_per_day = 16.25 where id"
"${D[@]}" -f "$M/0006_core_time_leave_sync.sql"
"${D[@]}" -f 50_update_0006_tests.sql
"${D[@]}" -f "$M/0007_atomic_leave_policies.sql"
"${D[@]}" -f 60_leave_policy_tests.sql
