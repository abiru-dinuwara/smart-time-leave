#!/bin/bash
# LOCAL TEST — DO NOT RUN AGAINST SUPABASE. Called by run_local_tests.sh after the SQL tests.
# Real concurrency: many separate database sessions at the same moment.
#   1. 8 sessions add the FIRST entries of a new day for the same user at once
#      -> exactly one daily timesheet must exist
#   2. 8 sessions submit the same day at once (double click / several tabs)
#      -> exactly one succeeds, the timesheet is submitted once, one history row
set -uo pipefail
DB="${1:-stl_test}"
P="psql -X -q -t -A -d $DB"
E2='00000000-0000-0000-0000-0000000000e2'
WEB='10000000-0000-0000-0000-000000000001'
APP='10000000-0000-0000-0000-000000000002'

as_e2() {  # run one SQL statement as employee E2 in its own session
  $P -c "select set_config('request.jwt.claim.sub', '$E2', false)" -c "set role authenticated" -c "$1" 2>&1
}

# a clean day inside the window for E2: today-3
D=$($P -c "select public.org_today() - 3")
$P -c "delete from public.time_entries where user_id = '$E2' and work_date = '$D'" \
   -c "delete from public.timesheet_reviews where user_id = '$E2' and work_date = '$D'" \
   -c "delete from public.daily_timesheets where user_id = '$E2' and work_date = '$D'" >/dev/null

pids=()
for i in 0 1 2 3 4 5 6 7; do
  h=$((8 + i))
  as_e2 "insert into public.time_entries(user_id,work_date,project_id,task,description,start_time,end_time,break_min)
         values (auth.uid(),'$D','$([ $((i % 2)) -eq 0 ] && echo $WEB || echo $APP)','T$i','Parallel','$h:00','$h:30',0)" > /tmp/stl_ins_$i.log &
  pids+=($!)
done
for p in "${pids[@]}"; do wait "$p"; done

sheets=$($P -c "select count(*) from public.daily_timesheets where user_id = '$E2' and work_date = '$D'")
entries=$($P -c "select count(*) from public.time_entries where user_id = '$E2' and work_date = '$D'")

pids=()
for i in 0 1 2 3 4 5 6 7; do
  as_e2 "select public.submit_timesheet_day('$D')" > /tmp/stl_sub_$i.log &
  pids+=($!)
done
for p in "${pids[@]}"; do wait "$p"; done

ok_submits=$(grep -L -i "error" /tmp/stl_sub_*.log | wc -l)
dup_refused=$(grep -l "already been submitted" /tmp/stl_sub_*.log | wc -l)
status=$($P -c "select status from public.daily_timesheets where user_id = '$E2' and work_date = '$D'")
hist=$($P -c "select count(*) from public.timesheet_reviews where user_id = '$E2' and work_date = '$D' and action = 'Submitted'")

$P -c "insert into test.results(name, pass, detail) values
  ('Concurrency: 8 parallel first entries -> ONE daily timesheet', $sheets = 1, 'sheets=$sheets'),
  ('Concurrency: all 8 parallel entries saved in that timesheet', $entries = 8, 'entries=$entries'),
  ('Concurrency: 8 parallel submits -> exactly one succeeds', $ok_submits = 1, 'succeeded=$ok_submits'),
  ('Concurrency: the other 7 are refused as duplicates', $dup_refused = 7, 'refused=$dup_refused'),
  ('Concurrency: day is submitted once, one history row', '$status' = 'submitted' and $hist = 1, 'status=$status history=$hist')" >/dev/null
rm -f /tmp/stl_ins_*.log /tmp/stl_sub_*.log
