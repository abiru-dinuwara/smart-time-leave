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
fresh12_db="${test_db}_fresh12"
fresh18_db="${test_db}_fresh18"
fresh19_db="${test_db}_fresh19"
fresh20_db="${test_db}_fresh20"
cleanup() {
  "${P[@]}" -d postgres -c "drop database if exists $test_db" || true
  "${P[@]}" -d postgres -c "drop database if exists $fresh_db" || true
  "${P[@]}" -d postgres -c "drop database if exists $fresh10_db" || true
  "${P[@]}" -d postgres -c "drop database if exists $fresh11_db" || true
  "${P[@]}" -d postgres -c "drop database if exists $fresh12_db" || true
  "${P[@]}" -d postgres -c "drop database if exists $fresh18_db" || true
  "${P[@]}" -d postgres -c "drop database if exists $fresh19_db" || true
  "${P[@]}" -d postgres -c "drop database if exists $fresh20_db" || true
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

# ---- UPDATE 0012 ------------------------------------------------------------
# Apply 0012 ON TOP of the populated 0011 database (realistic upgrade), check a
# second run stops, then run the QA remediation suite.
errf=$(mktemp)
"${D[@]}" -f "$M/0012_qa_remediation_security_stability.sql" 2>"$errf" || { cat "$errf" >&2; exit 1; }
grep "UPDATE 0012" "$errf" || true
if "${D[@]}" -f "$M/0012_qa_remediation_security_stability.sql" >/dev/null 2>"$errf"; then
  echo "FAIL: 0012 ran twice." >&2; exit 1
fi
grep -q "UPDATE 0012 STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
echo "OK: a second run of 0012 stops and changes nothing."
"${D[@]}" -f 93_update_0012_tests.sql
"${D[@]}" -f 95_account_provisioning_tests.sql   # in-app account creation, database side

# ---- UPDATE 0013 ------------------------------------------------------------
# Project-date warnings (BUG-005) and authorised allowance exceptions (BUG-004),
# applied on top of the populated 0012 database; a second run must stop.
"${D[@]}" -f "$M/0013_project_dates_allowance_exceptions.sql"
errf=$(mktemp)
if "${D[@]}" -f "$M/0013_project_dates_allowance_exceptions.sql" >/dev/null 2>"$errf"; then
  echo "FAIL: 0013 ran twice." >&2; exit 1
fi
grep -q "UPDATE 0013 STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
echo "OK: a second run of 0013 stops and changes nothing."
"${D[@]}" -f 96_update_0013_tests.sql
# rollback then re-apply 0013 must succeed (the rollback keeps the explanation column)
"${D[@]}" -f ../rollback/0013_rollback.sql
"${D[@]}" -f "$M/0013_project_dates_allowance_exceptions.sql"
echo "OK: 0013 rollback and re-apply round trip."

# ---- UPDATE 0014 ------------------------------------------------------------
# Profile privacy, read-only notifications, working-day helpers; applied on top
# of the populated 0013 database; a second run must stop; rollback round trip.
"${D[@]}" -f "$M/0014_privacy_notifications_working_days.sql"
errf=$(mktemp)
if "${D[@]}" -f "$M/0014_privacy_notifications_working_days.sql" >/dev/null 2>"$errf"; then
  echo "FAIL: 0014 ran twice." >&2; exit 1
fi
grep -q "UPDATE 0014 STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
echo "OK: a second run of 0014 stops and changes nothing."
"${D[@]}" -f 97_update_0014_tests.sql
"${D[@]}" -f ../rollback/0014_rollback.sql
"${D[@]}" -f "$M/0014_privacy_notifications_working_days.sql"
"${D[@]}" -f 97_update_0014_tests.sql
echo "OK: 0014 rollback and re-apply round trip."

# ---- UPDATE 0015 ------------------------------------------------------------
# Capacity forecast, exports and reminders, applied on top of the populated
# 0014 database; a second run must stop; rollback then re-apply must succeed.
"${D[@]}" -f "$M/0015_phase1_exports_reminders_capacity.sql"
errf=$(mktemp)
if "${D[@]}" -f "$M/0015_phase1_exports_reminders_capacity.sql" >/dev/null 2>"$errf"; then
  echo "FAIL: 0015 ran twice." >&2; exit 1
fi
grep -q "UPDATE 0015 STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
echo "OK: a second run of 0015 stops and changes nothing."
"${D[@]}" -f 97_update_0015_tests.sql
"${D[@]}" -f ../rollback/0015_rollback.sql
"${D[@]}" -f "$M/0015_phase1_exports_reminders_capacity.sql"
echo "OK: 0015 rollback and re-apply round trip."

# ---- UPDATE 0016 ------------------------------------------------------------
# Private calendar address for meeting suggestions, applied on top of the populated
# 0015 database; a second run must stop; rollback then re-apply must succeed.
"${D[@]}" -f "$M/0016_calendar_link.sql"
errf=$(mktemp)
if "${D[@]}" -f "$M/0016_calendar_link.sql" >/dev/null 2>"$errf"; then
  echo "FAIL: 0016 ran twice." >&2; exit 1
fi
grep -q "UPDATE 0016 STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
echo "OK: a second run of 0016 stops and changes nothing."
"${D[@]}" -f 98_update_0016_tests.sql
"${D[@]}" -f ../rollback/0016_rollback.sql
"${D[@]}" -f "$M/0016_calendar_link.sql"
echo "OK: 0016 rollback and re-apply round trip."

# ---- UPDATE 0017 ------------------------------------------------------------
# Private calendar feed link, applied on top of the populated 0016 database; a second run
# must stop; rollback then re-apply must succeed.
"${D[@]}" -f "$M/0017_calendar_feed.sql"
errf=$(mktemp)
if "${D[@]}" -f "$M/0017_calendar_feed.sql" >/dev/null 2>"$errf"; then
  echo "FAIL: 0017 ran twice." >&2; exit 1
fi
grep -q "UPDATE 0017 STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
echo "OK: a second run of 0017 stops and changes nothing."
"${D[@]}" -f 99_update_0017_tests.sql
"${D[@]}" -f ../rollback/0017_rollback.sql
"${D[@]}" -f "$M/0017_calendar_feed.sql"
echo "OK: 0017 rollback and re-apply round trip."

# ---- UPDATE 0018 ------------------------------------------------------------
# Leave assistant calendar + project milestones; applied on top of the populated
# 0017 database; a second run must stop; rollback keeps the milestone rows (the
# table is renamed) and re-applying brings them back.
"${D[@]}" -f "$M/0018_leave_assistant_calendar_milestones.sql"
errf=$(mktemp)
if "${D[@]}" -f "$M/0018_leave_assistant_calendar_milestones.sql" >/dev/null 2>"$errf"; then
  echo "FAIL: 0018 ran twice." >&2; exit 1
fi
grep -q "UPDATE 0018 STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
echo "OK: a second run of 0018 stops and changes nothing."
"${D[@]}" -f 100_update_0018_tests.sql
# a milestone saved before the rollback must still be there after rollback + re-apply
"${D[@]}" -c "insert into public.project_milestones(project_id, name, kind, milestone_date) select id, 'Keep me', 'release', date '2031-05-05' from public.projects order by created_at limit 1"
"${D[@]}" -f ../rollback/0018_rollback.sql
[[ -z "$("${D[@]}" -tA -c "select 1 where to_regprocedure('public.leave_assist_calendar(integer)') is not null or to_regclass('public.project_milestones') is not null")" ]] || { echo "FAIL: rollback left 0018 in place." >&2; exit 1; }
[[ "$("${D[@]}" -tA -c "select count(*) from public.project_milestones_0018_saved where name = 'Keep me'")" == "1" ]] || { echo "FAIL: rollback did not keep the milestone rows." >&2; exit 1; }
"${D[@]}" -f "$M/0018_leave_assistant_calendar_milestones.sql"
[[ "$("${D[@]}" -tA -c "select count(*) from public.project_milestones where name = 'Keep me'")" == "1" ]] || { echo "FAIL: re-applying 0018 lost the milestone rows." >&2; exit 1; }
# (100_update_0018_tests.sql leaves its own leave requests behind, so it is not run twice on one database;
#  a fresh install below runs it again from scratch)
[[ "$("${D[@]}" -tA -c "select relrowsecurity from pg_class where oid = 'public.project_milestones'::regclass")" == "t" ]] || { echo "FAIL: row level security missing after re-apply." >&2; exit 1; }
[[ "$("${D[@]}" -tA -c "select count(*) from pg_policy where polrelid = 'public.project_milestones'::regclass")" == "4" ]] || { echo "FAIL: milestone policies missing after re-apply." >&2; exit 1; }
echo "OK: 0018 rollback and re-apply round trip keeps milestones."

# ---- UPDATE 0019 ------------------------------------------------------------
# Google Calendar connections and timesheet suggestions; applied on top of the populated
# 0018 database; a second run must stop; two-session concurrency checks; the rollback deletes
# credentials but keeps the suggestion records, and re-applying brings them back.
"${D[@]}" -f "$M/0019_google_calendar_timesheet_suggestions.sql"
errf=$(mktemp)
if "${D[@]}" -f "$M/0019_google_calendar_timesheet_suggestions.sql" >/dev/null 2>"$errf"; then
  echo "FAIL: 0019 ran twice." >&2; exit 1
fi
grep -q "UPDATE 0019 STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
echo "OK: a second run of 0019 stops and changes nothing."
"${D[@]}" -f 101_update_0019_tests.sql
PSQL_DB="$test_db" bash 101_concurrency_0019.sh
# a dismissed suggestion and a stored credential exist before the rollback
"${D[@]}" -c "insert into public.timesheet_suggestions(user_id, provider, source_calendar_id, external_event_id, event_title, work_date, start_time, end_time, suggested_duration_minutes, status) select id, 'google_calendar', 'keep@x.test', 'keep-me', 'Keep me', current_date, '09:00', '09:30', 30, 'dismissed' from public.profiles order by created_at limit 1"
"${D[@]}" -f ../rollback/0019_rollback.sql
[[ -z "$("${D[@]}" -tA -c "select 1 where to_regclass('public.calendar_connections') is not null or to_regclass('public.calendar_connection_secrets') is not null or to_regclass('public.calendar_oauth_transactions') is not null or to_regclass('public.timesheet_suggestions') is not null or to_regprocedure('public.sync_timesheet_suggestions(uuid,text,text,date,jsonb)') is not null")" ]] || { echo "FAIL: rollback left 0019 in place." >&2; exit 1; }
[[ "$("${D[@]}" -tA -c "select count(*) from public.timesheet_suggestions_0019_saved where external_event_id = 'keep-me' and status = 'dismissed'")" == "1" ]] || { echo "FAIL: rollback did not keep the suggestion records." >&2; exit 1; }
errf=$(mktemp)
if "${D[@]}" -f ../rollback/0019_rollback.sql >/dev/null 2>"$errf"; then echo "FAIL: 0019 rollback ran twice." >&2; exit 1; fi
grep -q "0019 ROLLBACK STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
"${D[@]}" -f "$M/0019_google_calendar_timesheet_suggestions.sql"
[[ "$("${D[@]}" -tA -c "select count(*) from public.timesheet_suggestions where external_event_id = 'keep-me' and status = 'dismissed'")" == "1" ]] || { echo "FAIL: re-applying 0019 lost the suggestion records." >&2; exit 1; }
[[ "$("${D[@]}" -tA -c "select count(*) from public.calendar_connections")" == "0" ]] || { echo "FAIL: rollback should have removed every stored connection." >&2; exit 1; }
[[ "$("${D[@]}" -tA -c "select count(*) from pg_class where oid in ('public.calendar_connections'::regclass, 'public.calendar_connection_secrets'::regclass, 'public.calendar_oauth_transactions'::regclass, 'public.timesheet_suggestions'::regclass) and relrowsecurity")" == "4" ]] || { echo "FAIL: row level security missing after re-apply." >&2; exit 1; }
"${D[@]}" -c "delete from public.timesheet_suggestions where external_event_id = 'keep-me'"
echo "OK: 0019 rollback deletes credentials, keeps suggestion records; re-apply restores them."

# ---- UPDATE 0020 ------------------------------------------------------------
# Jira connection (sites), Jira worklog / activity suggestions and project mappings; applied on top of the
# populated 0019 database; a second run must stop; two-session concurrency; the rollback deletes Jira
# credentials and mappings are kept aside, and re-applying works; the Google (0019) tests still pass afterwards.
"${D[@]}" -f "$M/0020_jira_timesheet_suggestions.sql"
errf=$(mktemp)
if "${D[@]}" -f "$M/0020_jira_timesheet_suggestions.sql" >/dev/null 2>"$errf"; then
  echo "FAIL: 0020 ran twice." >&2; exit 1
fi
grep -q "UPDATE 0020 STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
echo "OK: a second run of 0020 stops and changes nothing."
"${D[@]}" -f 102_update_0020_tests.sql
PSQL_DB="$test_db" bash 102_concurrency_0020.sh
# a Jira suggestion, a mapping and a stored credential exist before the rollback; a Google suggestion must survive it
"${D[@]}" -c "insert into public.timesheet_suggestions(user_id, provider, source_calendar_id, external_event_id, event_title, work_date, start_time, end_time, suggested_duration_minutes, status, source_kind) select id, 'jira', 'site-1', 'worklog:keep', 'Keep Jira', current_date, '09:00', '09:30', 30, 'dismissed', 'worklog' from public.profiles order by created_at limit 1"
"${D[@]}" -c "insert into public.timesheet_suggestions(user_id, provider, source_calendar_id, external_event_id, event_title, work_date, start_time, end_time, suggested_duration_minutes, status) select id, 'google_calendar', 'keep@x.test', 'keep-google', 'Keep Google', current_date, '10:00', '10:30', 30, 'dismissed' from public.profiles order by created_at limit 1"
"${D[@]}" -c "insert into public.jira_project_mappings(site_id, site_name, jira_project_key, project_id) select 'site-keep', 'Keep', 'KEEP', id from public.projects order by created_at limit 1"
"${D[@]}" -f ../rollback/0020_rollback.sql
[[ -z "$("${D[@]}" -tA -c "select 1 where to_regclass('public.jira_project_mappings') is not null or to_regprocedure('public.sync_jira_suggestions(uuid,text,date,jsonb)') is not null or to_regprocedure('public.select_jira_site(text)') is not null or exists (select 1 from information_schema.columns where table_name = 'timesheet_suggestions' and column_name = 'source_kind') or exists (select 1 from public.calendar_connections where provider = 'jira')")" ]] || { echo "FAIL: rollback left 0020 in place." >&2; exit 1; }
[[ "$("${D[@]}" -tA -c "select count(*) from public.jira_project_mappings_0020_saved where jira_project_key = 'KEEP'")" == "1" ]] || { echo "FAIL: rollback did not keep the mapping records." >&2; exit 1; }
[[ "$("${D[@]}" -tA -c "select count(*) from public.timesheet_suggestions_0020_saved where external_event_id = 'worklog:keep'")" == "1" ]] || { echo "FAIL: rollback did not keep the Jira suggestion records." >&2; exit 1; }
[[ "$("${D[@]}" -tA -c "select count(*) from public.timesheet_suggestions where external_event_id = 'keep-google' and status = 'dismissed'")" == "1" ]] || { echo "FAIL: rollback removed Google suggestions." >&2; exit 1; }
[[ "$("${D[@]}" -tA -c "select count(*) from public.calendar_connections where provider = 'google_calendar'")" -ge 1 ]] || { echo "FAIL: rollback removed Google connections." >&2; exit 1; }
errf=$(mktemp)
if "${D[@]}" -f ../rollback/0020_rollback.sql >/dev/null 2>"$errf"; then echo "FAIL: 0020 rollback ran twice." >&2; exit 1; fi
grep -q "0020 ROLLBACK STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
"${D[@]}" -f "$M/0020_jira_timesheet_suggestions.sql"
[[ "$("${D[@]}" -tA -c "select count(*) from pg_class where oid in ('public.jira_project_mappings'::regclass, 'public.calendar_connections'::regclass, 'public.timesheet_suggestions'::regclass) and relrowsecurity")" == "3" ]] || { echo "FAIL: row level security missing after re-apply." >&2; exit 1; }
"${D[@]}" -c "delete from public.timesheet_suggestions where external_event_id in ('keep-google')"
echo "OK: 0020 rollback removes Jira credentials, keeps records aside and leaves Google untouched; re-apply works."


# ---- UPDATE 0021 ------------------------------------------------------------
# Atlassian personal data reporting support, applied on top of the populated 0020 database; a second run
# must stop; the rollback removes it and re-applying works.
"${D[@]}" -f "$M/0021_jira_personal_data_reporting.sql"
errf=$(mktemp)
if "${D[@]}" -f "$M/0021_jira_personal_data_reporting.sql" >/dev/null 2>"$errf"; then echo "FAIL: 0021 ran twice." >&2; exit 1; fi
grep -q "UPDATE 0021 STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
"${D[@]}" -f 103_update_0021_tests.sql
"${D[@]}" -f ../rollback/0021_rollback.sql
[[ -z "$("${D[@]}" -tA -c "select 1 where to_regprocedure('public.jira_privacy_accounts()') is not null or exists (select 1 from information_schema.columns where table_name = 'calendar_connections' and column_name = 'personal_data_refreshed_at')")" ]] || { echo "FAIL: rollback left 0021 in place." >&2; exit 1; }
errf=$(mktemp)
if "${D[@]}" -f ../rollback/0021_rollback.sql >/dev/null 2>"$errf"; then echo "FAIL: 0021 rollback ran twice." >&2; exit 1; fi
grep -q "0021 ROLLBACK STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
"${D[@]}" -f "$M/0021_jira_personal_data_reporting.sql"
echo "OK: 0021 applies, a second run stops, the rollback removes it, re-apply works."


# ---- UPDATE 0022 ------------------------------------------------------------
# Approved leave -> the employee's own Google Calendar: the outbox, the trigger on the absence
# records, the employee controls and the worker functions; a second run must stop; two-session
# concurrency; the rollback removes it and re-applying works.
"${D[@]}" -f "$M/0022_leave_calendar_sync.sql"
errf=$(mktemp)
if "${D[@]}" -f "$M/0022_leave_calendar_sync.sql" >/dev/null 2>"$errf"; then echo "FAIL: 0022 ran twice." >&2; exit 1; fi
grep -q "UPDATE 0022 STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
"${D[@]}" -f 104_update_0022_tests.sql
PSQL_DB="$test_db" bash 104_concurrency_0022.sh
"${D[@]}" -f ../rollback/0022_rollback.sql
[[ -z "$("${D[@]}" -tA -c "select 1 where to_regclass('public.leave_calendar_events') is not null or to_regprocedure('public.leave_calendar_claim(int,uuid)') is not null or exists (select 1 from information_schema.columns where table_name = 'calendar_connections' and column_name = 'leave_sync_enabled')")" ]] || { echo "FAIL: rollback left 0022 in place." >&2; exit 1; }
[[ "$("${D[@]}" -tA -c "select count(*) from public.leave_calendar_events_0022_saved")" -ge 1 ]] || { echo "FAIL: rollback did not keep the calendar event records." >&2; exit 1; }
[[ "$("${D[@]}" -tA -c "select count(*) from public.leave_time_records where status = 'active'")" -ge 1 ]] || { echo "FAIL: rollback touched the approved absence records." >&2; exit 1; }
[[ "$("${D[@]}" -tA -c "select count(*) from public.calendar_connections")" -ge 1 ]] || { echo "FAIL: rollback removed calendar connections." >&2; exit 1; }
errf=$(mktemp)
if "${D[@]}" -f ../rollback/0022_rollback.sql >/dev/null 2>"$errf"; then echo "FAIL: 0022 rollback ran twice." >&2; exit 1; fi
grep -q "0022 ROLLBACK STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
"${D[@]}" -f "$M/0022_leave_calendar_sync.sql"
echo "OK: 0022 applies, a second run stops, the rollback keeps the records aside, re-apply works."


# ---- UPDATE 0023 ------------------------------------------------------------
# Capacity planning, utilisation and the HR reports: the planning rules, the capacity arithmetic,
# role and tenant isolation, the report contents; a second run must stop; the rollback keeps the
# planned work aside and re-applying works.
"${D[@]}" -f "$M/0023_capacity_planning_reporting.sql"
errf=$(mktemp)
if "${D[@]}" -f "$M/0023_capacity_planning_reporting.sql" >/dev/null 2>"$errf"; then echo "FAIL: 0023 ran twice." >&2; exit 1; fi
grep -q "UPDATE 0023 STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
"${D[@]}" -f 105_update_0023_tests.sql
"${D[@]}" -f ../rollback/0023_rollback.sql
[[ -z "$("${D[@]}" -tA -c "select 1 where to_regclass('public.project_allocations') is not null or to_regprocedure('public.capacity_plan(date,date,text,uuid,text)') is not null")" ]] || { echo "FAIL: rollback left 0023 in place." >&2; exit 1; }
[[ -n "$("${D[@]}" -tA -c "select 1 from pg_class where relname = 'project_allocations_0023_saved'")" ]] || { echo "FAIL: rollback did not keep the planned work." >&2; exit 1; }
[[ -n "$("${D[@]}" -tA -c "select 1 where to_regprocedure('public.capacity_forecast(date,date,text,uuid)') is not null")" ]] || { echo "FAIL: rollback removed the 0015 capacity forecast." >&2; exit 1; }
errf=$(mktemp)
if "${D[@]}" -f ../rollback/0023_rollback.sql >/dev/null 2>"$errf"; then echo "FAIL: 0023 rollback ran twice." >&2; exit 1; fi
grep -q "0023 ROLLBACK STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
"${D[@]}" -f "$M/0023_capacity_planning_reporting.sql"
echo "OK: 0023 applies, a second run stops, the rollback keeps the planned work aside, re-apply works."


# ---- UPDATE 0024 ------------------------------------------------------------
# Real HR schedule changes must requeue half-days without rebuilding approved absence.
"${D[@]}" -f "$M/0024_leave_calendar_schedule_refresh.sql"
errf=$(mktemp)
if "${D[@]}" -f "$M/0024_leave_calendar_schedule_refresh.sql" >/dev/null 2>"$errf"; then echo "FAIL: 0024 ran twice." >&2; exit 1; fi
grep -q "UPDATE 0024 STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
"${D[@]}" -f 106_update_0024_tests.sql

# ---- UPDATE 0025 ------------------------------------------------------------
# Closes anonymous access to database functions (QA finding H1). Applied on top of the populated 0024
# database. It is idempotent, so a second run must succeed and change nothing. There is no rollback
# script on purpose (reversing it would re-open the leak).
"${D[@]}" -f "$M/0025_close_anonymous_function_access.sql"
"${D[@]}" -f "$M/0025_close_anonymous_function_access.sql"
"${D[@]}" -f 107_update_0025_tests.sql
echo "OK: 0025 applies, a second run is harmless, anonymous callers can reach only the calendar feed."

# ---- UPDATE 0026 ------------------------------------------------------------
"${D[@]}" -f "$M/0026_suggestion_review_guards.sql"
"${D[@]}" -f "$M/0026_suggestion_review_guards.sql"
"${D[@]}" -f 108_update_0026_tests.sql

# ---- FRESH INSTALL at the 0009 stage (historical: 0008 test expectations) ----
"${P[@]}" -d postgres -c "create database $fresh_db"
F=("${P[@]}" -d "$fresh_db")
"${F[@]}" -f 00_supabase_stub.sql
for m in "$M"/0*.sql; do
  case "$(basename "$m")" in 0010_*|0011_*|0012_*|0013_*|0014_*|0015_*|0016_*|0017_*|0018_*|0019_*|0020_*|0021_*|0022_*|0023_*|0024_*|0025_*|0026_*|0027_*|0028_*|0029_*|0030_*|0031_*|0032_*) continue ;; esac   # stop at 0009 for this historical suite
  "${F[@]}" -f "$m"
done
"${F[@]}" -f 30_test_helpers.sql
"${F[@]}" -f 71_fresh_install_tests.sql

# ---- FRESH INSTALL through 0010 (final schema) -------------------------------
"${P[@]}" -d postgres -c "create database $fresh10_db"
G=("${P[@]}" -d "$fresh10_db")
"${G[@]}" -f 00_supabase_stub.sql
for m in "$M"/0*.sql; do
  case "$(basename "$m")" in 0011_*|0012_*|0013_*|0014_*|0015_*|0016_*|0017_*|0018_*|0019_*|0020_*|0021_*|0022_*|0023_*|0024_*|0025_*|0026_*|0027_*|0028_*|0029_*|0030_*|0031_*|0032_*) continue ;; esac   # stop at 0010 for this historical suite
  "${G[@]}" -f "$m"
done
"${G[@]}" -f 30_test_helpers.sql
"${G[@]}" -f 81_fresh_install_0010_tests.sql

# ---- FRESH INSTALL through 0011 (final schema) -------------------------------
"${P[@]}" -d postgres -c "create database $fresh11_db"
H=("${P[@]}" -d "$fresh11_db")
"${H[@]}" -f 00_supabase_stub.sql
for m in "$M"/0*.sql; do
  case "$(basename "$m")" in 0012_*|0013_*|0014_*|0015_*|0016_*|0017_*|0018_*|0019_*|0020_*|0021_*|0022_*|0023_*|0024_*|0025_*|0026_*|0027_*|0028_*|0029_*|0030_*|0031_*|0032_*) continue ;; esac   # stop at 0011 for this historical suite
  "${H[@]}" -f "$m"
done
"${H[@]}" -f 30_test_helpers.sql
"${H[@]}" -f 92_fresh_install_0011_tests.sql
# BUG-001 reproduction: at 0011 (with the five-day project visibility file) a
# Project Manager's INSERT … RETURNING on projects is refused by RLS.
pm=$("${H[@]}" -tA -c "insert into auth.users(id, email, raw_user_meta_data) values ('0b000000-0000-0000-0000-0000000000d9', 'pm-repro@fresh11.test', '{\"full_name\":\"Repro PM\"}'); select public.operator_set_role('0b000000-0000-0000-0000-0000000000d9', 'pm', '0b000000-0000-0000-0000-0000000000b1'); select 'ok'")
errf=$(mktemp)
if "${H[@]}" -c "select test.login('0b000000-0000-0000-0000-0000000000d9'); set role authenticated; insert into public.projects(code, name, pm_id) values ('REPRO', 'Repro', auth.uid()) returning id" >/dev/null 2>"$errf"; then
  echo "NOTE: BUG-001 did not reproduce at 0011 on this PostgreSQL version." >&2
else
  grep -q "row-level security" "$errf" || { cat "$errf" >&2; exit 1; }
  echo "OK: BUG-001 reproduced at 0011 (PM project INSERT … RETURNING refused by RLS)."
fi
rm -f "$errf"

# ---- FRESH INSTALL through 0012 (every migration file) -----------------------
"${P[@]}" -d postgres -c "create database $fresh12_db"
J=("${P[@]}" -d "$fresh12_db")
"${J[@]}" -f 00_supabase_stub.sql
for m in "$M"/0*.sql; do
  case "$(basename "$m")" in 0018_*|0019_*|0020_*|0021_*|0022_*|0023_*|0024_*|0025_*|0026_*|0027_*|0028_*|0029_*|0030_*|0031_*|0032_*) continue ;; esac   # the 0012 rollback round trip below is checked without 0018
  "${J[@]}" -f "$m"
done
"${J[@]}" -f 30_test_helpers.sql
"${J[@]}" -f 92_fresh_install_0011_tests.sql   # 0011 behaviour still holds with 0012 applied
"${J[@]}" -f 94_fresh_install_0012_tests.sql
"${J[@]}" -f 96_update_0013_tests.sql         # 0013 on a fresh install (every migration file)
"${J[@]}" -f 97_update_0014_tests.sql         # 0014 on a fresh install (every migration file)
"${J[@]}" -f 97_update_0015_tests.sql         # 0015 on a fresh install
"${J[@]}" -f 98_update_0016_tests.sql         # 0016 on a fresh install
"${J[@]}" -f 99_update_0017_tests.sql         # 0017 on a fresh install

# ---- 0012 rollback round trip (recovery script) -------------------------------
# rollback -> schema identical to before 0012 is not checkable here without a
# pre-0012 copy, so check: apply rollback, re-apply 0012, schema identical to
# the state before the rollback; and a rollback on an already rolled-back
# database stops changing nothing.
clean() { grep -v '^\\\(un\)\?restrict ' ; }
pg_dump -s -d "$fresh12_db" | clean > "${fresh12_db}_a.sql"
"${J[@]}" -f ../rollback/0012_rollback.sql
[[ -z "$("${J[@]}" -tA -c "select 1 where to_regprocedure('public.remove_holiday(uuid,text,boolean)') is not null")" ]] || { echo "FAIL: rollback left 0012 in place." >&2; exit 1; }
"${J[@]}" -f "$M/0012_qa_remediation_security_stability.sql" 2>/dev/null
pg_dump -s -d "$fresh12_db" | clean > "${fresh12_db}_b.sql"
if ! diff -q "${fresh12_db}_a.sql" "${fresh12_db}_b.sql" >/dev/null; then
  diff "${fresh12_db}_a.sql" "${fresh12_db}_b.sql" | head -40 >&2; echo "FAIL: 0012 rollback + re-apply changed the schema." >&2; exit 1
fi
rm -f "${fresh12_db}_a.sql" "${fresh12_db}_b.sql"
"${J[@]}" -f ../rollback/0012_rollback.sql >/dev/null 2>&1
errf=$(mktemp)
if "${J[@]}" -f ../rollback/0012_rollback.sql >/dev/null 2>"$errf"; then echo "FAIL: 0012 rollback ran twice." >&2; exit 1; fi
grep -q "0012 ROLLBACK STOPPED" "$errf" || { cat "$errf" >&2; exit 1; }
rm -f "$errf"
echo "OK: 0012 rollback and re-apply round trip leaves the schema identical."

# ---- FRESH INSTALL through 0018 (every migration file) -----------------------
"${P[@]}" -d postgres -c "create database $fresh18_db"
K=("${P[@]}" -d "$fresh18_db")
"${K[@]}" -f 00_supabase_stub.sql
for m in "$M"/0*.sql; do [[ "$(basename "$m")" == 0028_* || "$(basename "$m")" == 0029_* || "$(basename "$m")" == 0030_* || "$(basename "$m")" == 0031_* || "$(basename "$m")" == 0032_* ]] && continue; "${K[@]}" -f "$m"; done
"${K[@]}" -f 30_test_helpers.sql
"${K[@]}" -f 100_update_0018_tests.sql
echo "OK: 0018 on a fresh install of every migration."

# ---- FRESH INSTALL through 0019 (every migration file) -----------------------
"${P[@]}" -d postgres -c "create database $fresh19_db"
L=("${P[@]}" -d "$fresh19_db")
"${L[@]}" -f 00_supabase_stub.sql
for m in "$M"/0*.sql; do [[ "$(basename "$m")" == 0028_* || "$(basename "$m")" == 0029_* || "$(basename "$m")" == 0030_* || "$(basename "$m")" == 0031_* || "$(basename "$m")" == 0032_* ]] && continue; "${L[@]}" -f "$m"; done
"${L[@]}" -f 30_test_helpers.sql
"${L[@]}" -f 101_update_0019_tests.sql
PSQL_DB="$fresh19_db" bash 101_concurrency_0019.sh
echo "OK: 0019 on a fresh install of every migration."

# ---- FRESH INSTALL through 0020 (every migration file) -----------------------
"${P[@]}" -d postgres -c "create database $fresh20_db"
N=("${P[@]}" -d "$fresh20_db")
"${N[@]}" -f 00_supabase_stub.sql
for m in "$M"/0*.sql; do [[ "$(basename "$m")" == 0028_* || "$(basename "$m")" == 0029_* || "$(basename "$m")" == 0030_* || "$(basename "$m")" == 0031_* || "$(basename "$m")" == 0032_* ]] && continue; "${N[@]}" -f "$m"; done
"${N[@]}" -f 30_test_helpers.sql
"${N[@]}" -f 101_update_0019_tests.sql
PSQL_DB="$fresh20_db" bash 101_concurrency_0019.sh
"${N[@]}" -f 102_update_0020_tests.sql
PSQL_DB="$fresh20_db" bash 102_concurrency_0020.sh
"${N[@]}" -f 103_update_0021_tests.sql
"${N[@]}" -f 104_update_0022_tests.sql
PSQL_DB="$fresh20_db" bash 104_concurrency_0022.sh
"${N[@]}" -f 105_update_0023_tests.sql
"${N[@]}" -f 106_update_0024_tests.sql
"${N[@]}" -f 107_update_0025_tests.sql
"${N[@]}" -f 108_update_0026_tests.sql
"${N[@]}" -f 109_update_0027_tests.sql
echo "OK: 0020 to 0027 on a fresh install through 0027."
"${N[@]}" -f "$M/0028_role_workspace_permissions.sql"
"${N[@]}" -f "$M/0028_role_workspace_permissions.sql" # verify safe re-application
"${N[@]}" -f 111_update_0028_tests.sql
echo "OK: 0028 role workspaces after 0027."
"${N[@]}" -f 112_update_0029_before.sql
"${N[@]}" -f "$M/0029_project_creation_returning.sql"
"${N[@]}" -f "$M/0029_project_creation_returning.sql"
"${N[@]}" -f 112_update_0029_after.sql
echo "OK: 0029 project creation and role permissions."
"${N[@]}" -f "$M/0030_project_plan_reconciliation.sql"
"${N[@]}" -f "$M/0030_project_plan_reconciliation.sql"
"${N[@]}" -f 113_update_0030_tests.sql
echo "OK: 0030 project plan reconciliation."
"${N[@]}" -f "$M/0031_fixed_budget_auto_planning.sql"
"${N[@]}" -f "$M/0031_fixed_budget_auto_planning.sql"
"${N[@]}" -f 114_update_0031_tests.sql
echo "OK: 0031 automatic fixed-budget planning."
"${N[@]}" -f "$M/0032_enterprise_business_rules.sql"
"${N[@]}" -f 115_update_0032_tests.sql
echo "OK: 0032 workforce planning queue and access guards."
echo "ALL DATABASE SUITES PASSED"
