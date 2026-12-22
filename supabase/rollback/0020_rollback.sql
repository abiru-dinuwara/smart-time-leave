-- =====================================================================
-- Rollback for 0020 — removes the Jira connection, Jira suggestions and Jira project mappings.
-- STOPS, changing nothing, if 0020 is not applied. 0019 (Google Calendar) stays in place and unchanged.
--
--   * Stored Jira credentials (the encrypted tokens of every Jira connection), unfinished Jira
--     connection attempts and Jira connection records are DELETED. Employees reconnect after a
--     re-apply. Also have people remove "Smart Time & Leave" at id.atlassian.com/manage-profile/apps
--     (Atlassian has no revocation endpoint) if the integration is being retired for good.
--   * Timesheet entries created from Jira suggestions are ordinary entries and are NOT touched.
--   * Jira suggestion rows are KEPT in timesheet_suggestions_0020_saved and Jira project mappings in
--     jira_project_mappings_0020_saved (both locked: row level security on, no policy, no app
--     privileges). Re-applying 0020 does not restore them; drop them yourself after checking them.
--     This script never does.
--   * Google Calendar suggestions are not changed.
--
-- Deploy the previous app build FIRST (or at the same time): the 0020 app build reads these
-- columns and calls these functions. Without them My Profile hides the Jira card.
-- =====================================================================
begin;
do $pre$
begin
  if to_regclass('public.jira_project_mappings') is null then
    raise exception '0020 ROLLBACK STOPPED — nothing was changed. 0020 is not applied.';
  end if;
end $pre$;

drop function if exists public.sync_jira_suggestions(uuid, text, date, jsonb);
drop function if exists public.integration_connection_remove(uuid, text);
drop function if exists public.integration_connection_save(uuid, text, text, text, text, text, text, timestamptz, jsonb);
drop function if exists public.select_jira_site(text);
drop function if exists public.remove_jira_project_mapping(uuid);
drop function if exists public.set_jira_project_mapping(uuid, text, text);
drop function if exists public.jira_sites_for_mapping();

-- mappings: kept, locked
-- (a copy, then the original is dropped, so that re-applying 0020 can re-create the table and its constraint names)
create table public.jira_project_mappings_0020_saved as select * from public.jira_project_mappings;
alter table public.jira_project_mappings_0020_saved enable row level security;
revoke all on public.jira_project_mappings_0020_saved from public, anon, authenticated, service_role;
drop table public.jira_project_mappings;

-- Jira suggestions: kept, locked; the table is returned to its 0019 shape
create table public.timesheet_suggestions_0020_saved as select * from public.timesheet_suggestions where provider = 'jira';
alter table public.timesheet_suggestions_0020_saved enable row level security;
revoke all on public.timesheet_suggestions_0020_saved from public, anon, authenticated, service_role;
delete from public.timesheet_suggestions where provider = 'jira';

drop index if exists public.timesheet_suggestions_issue_idx;
alter table public.timesheet_suggestions drop constraint timesheet_suggestions_times_chk;
alter table public.timesheet_suggestions
  alter column start_time set not null,
  alter column end_time set not null,
  alter column suggested_duration_minutes set not null;
alter table public.timesheet_suggestions add constraint timesheet_suggestions_times_chk check (end_time > start_time);
alter table public.timesheet_suggestions drop column source_kind, drop column issue_key, drop column activity_at;

-- Jira connections and credentials are deleted (secrets go with them)
delete from public.calendar_oauth_transactions where provider = 'jira';
delete from public.calendar_connections where provider = 'jira';
alter table public.calendar_connections drop column site_id, drop column site_name, drop column site_url, drop column sites;

-- accept_timesheet_suggestion: back to the 0019 definition
create or replace function public.accept_timesheet_suggestion(
  p_id uuid, p_project uuid, p_task text, p_description text,
  p_start time, p_end time, p_break int default 0, p_outside_note text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  uid  uuid := auth.uid();
  s    public.timesheet_suggestions;
  clash record;
  eid  uuid;
begin
  if uid is null or not public.is_member() then raise exception 'Not allowed.'; end if;

  select * into s from public.timesheet_suggestions where id = p_id and user_id = uid for update;
  if not found then raise exception 'SUGGESTION_GONE: This suggestion no longer exists.'; end if;
  if s.status = 'accepted'  then raise exception 'SUGGESTION_ACCEPTED: This suggestion was already accepted. Nothing was added again.'; end if;
  if s.status = 'dismissed' then raise exception 'SUGGESTION_DISMISSED: This suggestion was dismissed.'; end if;
  if s.status = 'withdrawn' then raise exception 'SUGGESTION_WITHDRAWN: This meeting is no longer in your calendar for this day (it was cancelled, declined or moved).'; end if;

  if p_start is null or p_end is null or p_end <= p_start then
    raise exception 'The end time must be later than the start time.';
  end if;

  -- same person's work and leave must not change while the entry is checked and written
  perform public._lock_worktime(uid);

  select e.start_time, e.end_time into clash from public.time_entries e
   where e.user_id = uid and e.work_date = s.work_date and e.start_time < p_end and e.end_time > p_start
   limit 1;
  if found then
    raise exception 'SUGGESTION_OVERLAP_ENTRY: This overlaps a timesheet entry you already have (%–%). Change the times or edit the existing entry first.',
      to_char(clash.start_time, 'HH24:MI'), to_char(clash.end_time, 'HH24:MI');
  end if;

  select x.event_title, x.start_time, x.end_time into clash from public.timesheet_suggestions x
   where x.user_id = uid and x.id <> s.id and x.work_date = s.work_date and x.status = 'pending'
     and x.start_time < p_end and x.end_time > p_start
   order by x.start_time limit 1;
  if found then
    raise exception 'SUGGESTION_OVERLAP_SUGGESTION: This overlaps another suggested meeting (% %–%). Dismiss one of them or change the times, so the same period is not counted twice.',
      coalesce(nullif(clash.event_title, ''), 'meeting'), to_char(clash.start_time, 'HH24:MI'), to_char(clash.end_time, 'HH24:MI');
  end if;

  insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min, outside_dates_note)
  values (uid, s.work_date, p_project, coalesce(p_task, ''), coalesce(p_description, ''), p_start, p_end, coalesce(p_break, 0), nullif(p_outside_note, ''))
  returning id into eid;

  update public.timesheet_suggestions
     set status = 'accepted', accepted_time_entry_id = eid, decided_at = now(), updated_at = now()
   where id = s.id;

  insert into public.audit_logs(actor_id, actor_name, action, detail)
  values (uid, (select full_name from public.profiles where id = uid), 'Calendar suggestion accepted',
          format('%s %s–%s added to the draft timesheet of %s (not submitted)', left(s.event_title, 80), to_char(p_start, 'HH24:MI'), to_char(p_end, 'HH24:MI'), s.work_date));
  return eid;
end $$;
revoke all on function public.accept_timesheet_suggestion(uuid, uuid, text, text, time, time, int, text) from public, anon;
grant execute on function public.accept_timesheet_suggestion(uuid, uuid, text, text, time, time, int, text) to authenticated;

insert into public.audit_logs(actor_name, action, detail)
values ('Database operator', 'Update 0020 rolled back',
        'Jira connections and stored credentials were deleted. Jira suggestion records were kept in timesheet_suggestions_0020_saved and project mappings in jira_project_mappings_0020_saved.');
commit;
notify pgrst, 'reload schema';
