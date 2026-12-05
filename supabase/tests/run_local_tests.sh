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
fresh_db="${test_db}_fresh"
fresh10_db="${test_db}_fresh10"
fresh11_db="${test_db}_fresh11"
cleanup() {
  "${P[@]}" -d postgres -c "drop database if exists $test_db" || true
  "${P[@]}" -d postgres -c "drop database if exists $fresh_db" || true
  "${P[@]}" -d postgres -c "drop database if exists $fresh10_db" || true
  "${P[@]}" -d postgres -c "drop database if exists $fresh11_db" || true
}
trap cleanup EXIT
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

# ---- UPDATE 0008 (files 0008 + 0009) ---------------------------------------
# Stage 1 adds the role values. Stage 2 must REFUSE to run (changing nothing)
# while active Leadership/Admin accounts have no operator-reviewed mapping.
"${D[@]}" -f "$M/0008_organisation_approval_hierarchy.sql"
errf=$(mktemp)
if "${D[@]}" -f "$M/0009_organisation_approval_hierarchy_rules.sql" >/dev/null 2>"$errf"; then
  echo "FAIL: 0009 ran without an operator-reviewed role mapping." >&2; exit 1
fi
grep -q "UPDATE 0008 STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
legacy=$("${D[@]}" -tA -c "select count(*) from public.profiles where role::text in ('leadership','admin')")
[[ "$legacy" -gt 0 ]] || { echo "FAIL: the refused 0009 run changed data." >&2; exit 1; }
echo "OK: 0009 refused to run without a reviewed mapping and changed nothing ($legacy legacy accounts untouched)."

"${D[@]}" -f 65_role_mapping_fixture.sql   # operator-reviewed mapping + legacy pending requests + snapshots
"${D[@]}" -f "$M/0009_organisation_approval_hierarchy_rules.sql"
"${D[@]}" -f 70_approval_hierarchy_tests.sql

# ---- UPDATE 0010 ------------------------------------------------------------
# Apply 0010 ON TOP of the populated 0009 database (realistic upgrade), then run
# the final-schema suite (System Administrator, CEO corrections, pending-leave
# editing, no deletion) and the two-session concurrency checks.
"${D[@]}" -f "$M/0010_restore_admin_and_leave_editing.sql"
"${D[@]}" -f 80_update_0010_admin_leave_tests.sql
PSQL_DB="$test_db" bash 82_concurrency_0010.sh

# ---- UPDATE 0011 ------------------------------------------------------------
# Apply 0011 ON TOP of the populated 0010 database (realistic upgrade, with
# approved / pending leave, timesheets and conflicts already present), then run
# the QA hardening suite and its two-session concurrency checks.
errf=$(mktemp)
"${D[@]}" -f "$M/0011_qa_validation_integrity.sql" 2>"$errf" || { cat "$errf" >&2; exit 1; }
grep "UPDATE 0011" "$errf" || true
if "${D[@]}" -f "$M/0011_qa_validation_integrity.sql" >/dev/null 2>"$errf"; then
  echo "FAIL: 0011 ran twice." >&2; exit 1
fi
grep -q "UPDATE 0011 STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
echo "OK: a second run of 0011 stops and changes nothing."
"${D[@]}" -f 90_update_0011_qa_tests.sql
PSQL_DB="$test_db" bash 91_concurrency_0011.sh


# ---- FRESH INSTALL at the 0009 stage (historical: 0008 test expectations) ----
"${P[@]}" -d postgres -c "create database $fresh_db"
F=("${P[@]}" -d "$fresh_db")
"${F[@]}" -f 00_supabase_stub.sql
for m in "$M"/0*.sql; do
  case "$(basename "$m")" in 0010_*|0011_*) continue ;; esac   # stop at 0009 for this historical suite
  "${F[@]}" -f "$m"
done
"${F[@]}" -f 30_test_helpers.sql
"${F[@]}" -f 71_fresh_install_tests.sql

# ---- FRESH INSTALL through 0010 (final schema) -------------------------------
"${P[@]}" -d postgres -c "create database $fresh10_db"
G=("${P[@]}" -d "$fresh10_db")
"${G[@]}" -f 00_supabase_stub.sql
for m in "$M"/0*.sql; do
  case "$(basename "$m")" in 0011_*) continue ;; esac   # stop at 0010 for this historical suite
  "${G[@]}" -f "$m"
done
"${G[@]}" -f 30_test_helpers.sql
"${G[@]}" -f 81_fresh_install_0010_tests.sql

# ---- FRESH INSTALL through 0011 (final schema) -------------------------------
"${P[@]}" -d postgres -c "create database $fresh11_db"
H=("${P[@]}" -d "$fresh11_db")
"${H[@]}" -f 00_supabase_stub.sql
for m in "$M"/0*.sql; do "${H[@]}" -f "$m"; done
"${H[@]}" -f 30_test_helpers.sql
"${H[@]}" -f 92_fresh_install_0011_tests.sql
echo "ALL DATABASE SUITES PASSED"
