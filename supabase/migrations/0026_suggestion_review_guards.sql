-- UPDATE 0026: suggestion review and disconnect correctness.
-- Run after 0025 (and 0024). Safe to re-run. No existing entries, approvals or leave are rewritten.
begin;
do $pre$ begin
  if to_regprocedure('public._leave_calendar_refresh_schedule(uuid,date)') is null
     or to_regprocedure('public.sync_jira_suggestions(uuid,text,date,jsonb)') is null then
    raise exception 'UPDATE 0026 STOPPED: apply updates through 0025 first.';
  end if;
end $pre$;

create or replace function public.accept_timesheet_suggestion(
  p_id uuid, p_project uuid, p_task text, p_description text,
  p_start time, p_end time, p_break int default 0, p_outside_note text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  uid  uuid := auth.uid();
  s    public.timesheet_suggestions;
  clash record;
  eid  uuid;
  sheet_status public.entry_status;
begin
  if uid is null or not public.is_member() then raise exception 'Not allowed.'; end if;

  perform public._lock_worktime(uid);

  select * into s from public.timesheet_suggestions where id = p_id and user_id = uid for update;
  if not found then raise exception 'SUGGESTION_GONE: This suggestion no longer exists.'; end if;
  if s.status = 'accepted'  then raise exception 'SUGGESTION_ACCEPTED: This suggestion was already accepted. Nothing was added again.'; end if;
  if s.status = 'dismissed' then raise exception 'SUGGESTION_DISMISSED: This suggestion was dismissed.'; end if;
  if s.status = 'withdrawn' then
    if s.provider = 'jira' then raise exception 'SUGGESTION_WITHDRAWN: This Jira item is no longer in Jira for this day (the worklog or activity was removed or moved).'; end if;
    raise exception 'SUGGESTION_WITHDRAWN: This meeting is no longer in your calendar for this day (it was cancelled, declined or moved).';
  end if;

  if p_start is null or p_end is null or p_end <= p_start then
    raise exception 'The end time must be later than the start time.';
  end if;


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

  -- A submitted day's normal 30-minute window must not auto-submit an accepted suggestion.
  -- submit_timesheet_day uses the same per-person lock, so this check is atomic with submission.
  if not public.timesheet_day_editable(uid, s.work_date) then
    raise exception 'This timesheet can no longer be edited.';
  end if;
  select status into sheet_status from public.daily_timesheets
   where user_id = uid and work_date = s.work_date for update;
  if sheet_status is not null and sheet_status not in ('draft', 'changes') then
    raise exception 'SUGGESTION_DRAFT_REQUIRED: Suggestions can only be added to a draft or a day returned for changes. This day has already been submitted or reviewed.';
  end if;

  insert into public.time_entries(user_id, work_date, project_id, task, description, start_time, end_time, break_min, outside_dates_note)
  values (uid, s.work_date, p_project, coalesce(p_task, ''), coalesce(p_description, ''), p_start, p_end, coalesce(p_break, 0), nullif(p_outside_note, ''))
  returning id into eid;

  update public.timesheet_suggestions
     set status = 'accepted', accepted_time_entry_id = eid, decided_at = now(), updated_at = now()
   where id = s.id;

  insert into public.audit_logs(actor_id, actor_name, action, detail)
  values (uid, (select full_name from public.profiles where id = uid),
          case when s.provider = 'jira' then 'Jira suggestion accepted' else 'Calendar suggestion accepted' end,
          format('%s %s–%s added to the draft timesheet of %s (not submitted)', left(s.event_title, 80), to_char(p_start, 'HH24:MI'), to_char(p_end, 'HH24:MI'), s.work_date));
  return eid;
end $$;

create or replace function public.sync_timesheet_suggestions(p_user uuid, p_provider text, p_calendar text, p_date date, p_items jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  it jsonb; s public.timesheet_suggestions;
  ids text[] := '{}';
  ins int := 0; upd int := 0; wd int := 0; chg int := 0; same int := 0; gone_acc int := 0;
  ext text; ttl text; tk text; ds text; st time; en time; dur int; pj uuid; cands uuid[]; resp text; src timestamptz;
  chg_json jsonb;
begin
  if p_user is null or not exists (select 1 from public.profiles where id = p_user and active and tracks_time) then raise exception 'Not allowed.'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) > 300 then raise exception 'Invalid suggestion list.'; end if;
  perform pg_advisory_xact_lock(hashtextextended('stl:suggestions:' || p_user::text, 0));
  if not exists (select 1 from public.calendar_connections
                 where user_id = p_user and provider = p_provider and connection_status = 'active') then
    raise exception 'SUGGESTION_CONNECTION_CHANGED: This source was disconnected or needs reconnection. Refresh Connected accounts before importing again.';
  end if;

  for it in select * from jsonb_array_elements(p_items) loop
    ext := nullif(btrim(it->>'external_id'), '');
    st := (it->>'start_time')::time;
    en := (it->>'end_time')::time;
    if ext is null or length(ext) > 1024 or st is null or en is null or en <= st then continue; end if;
    ids := ids || ext;
    dur := (extract(epoch from (en - st)) / 60)::int;
    ttl := left(coalesce(it->>'title', ''), 300);
    tk := left(coalesce(it->>'task', ''), 200);
    ds := left(coalesce(it->>'description', ''), 1000);
    resp := case when it->>'response' in ('accepted', 'tentative', 'needsAction', 'organizer') then it->>'response' end;
    src := nullif(it->>'source_updated', '')::timestamptz;
    -- only projects this person may log time on can be suggested
    pj := nullif(it->>'project_id', '')::uuid;
    if pj is not null and not public._can_log_to_project(p_user, pj) then pj := null; end if;
    select coalesce(array_agg(c), '{}') into cands
      from (select x::uuid as c from jsonb_array_elements_text(coalesce(it->'candidates', '[]'::jsonb)) x) q
     where public._can_log_to_project(p_user, q.c);

    select * into s from public.timesheet_suggestions
     where user_id = p_user and provider = p_provider and source_calendar_id = p_calendar and external_event_id = ext for update;
    if not found then
      insert into public.timesheet_suggestions(user_id, provider, source_calendar_id, external_event_id, event_title, suggested_project_id, candidate_project_ids,
                                               task, description, work_date, start_time, end_time, suggested_duration_minutes, self_response, source_updated_at)
      values (p_user, p_provider, p_calendar, ext, ttl, pj, cands, tk, ds, p_date, st, en, dur, resp, src);
      ins := ins + 1;
    elsif s.status in ('pending', 'withdrawn') then
      if s.status = 'withdrawn' or (s.work_date, s.start_time, s.end_time, s.event_title, s.suggested_project_id, s.candidate_project_ids, s.self_response)
         is distinct from (p_date, st, en, ttl, pj, cands, resp) then
        update public.timesheet_suggestions
           set work_date = p_date, start_time = st, end_time = en, suggested_duration_minutes = dur, event_title = ttl,
               suggested_project_id = pj, candidate_project_ids = cands, self_response = resp, source_updated_at = src,
               status = 'pending', source_change = null, updated_at = now(),
               -- the person has not decided yet, so the suggested wording follows the calendar
               task = tk, description = ds
         where id = s.id;
        upd := upd + 1;
      else
        same := same + 1;
      end if;
    else
      -- accepted / dismissed: keep the state, only record what the calendar says now
      if (s.work_date, s.start_time, s.end_time, s.event_title) is distinct from (p_date, st, en, ttl) then
        chg_json := jsonb_build_object('kind', 'changed', 'title', ttl, 'date', p_date, 'start', to_char(st, 'HH24:MI'), 'end', to_char(en, 'HH24:MI'));
        if s.status = 'accepted' and (s.source_change is null or (s.source_change - 'seen_at') is distinct from chg_json) then
          update public.timesheet_suggestions set source_change = chg_json || jsonb_build_object('seen_at', now()), updated_at = now() where id = s.id;
          chg := chg + 1;
        end if;
      elsif s.source_change is not null then
        update public.timesheet_suggestions set source_change = null, updated_at = now() where id = s.id;
      else
        same := same + 1;
      end if;
    end if;
  end loop;

  -- events of this day that are no longer in the calendar (cancelled, declined, deleted or moved away)
  with gone as (
    select id, status from public.timesheet_suggestions
     where user_id = p_user and provider = p_provider and source_calendar_id = p_calendar and work_date = p_date
       and status in ('pending', 'accepted') and not (external_event_id = any (ids))
     for update
  ), w as (
    update public.timesheet_suggestions t
       set status = case when g.status = 'pending' then 'withdrawn' else t.status end,
           source_change = jsonb_build_object('kind', 'cancelled', 'seen_at', now()), updated_at = now()
      from gone g
     where t.id = g.id and (g.status = 'pending' or t.source_change is null or t.source_change->>'kind' is distinct from 'cancelled')
    returning g.status as was
  )
  select count(*) filter (where was = 'pending'), count(*) filter (where was = 'accepted') into wd, gone_acc from w;
  chg := chg + gone_acc;  -- accepted ones whose meeting is gone: recorded only, the entry is never touched

  update public.calendar_connections set last_synced_at = now(), updated_at = now()
   where user_id = p_user and provider = p_provider and connection_status = 'active';

  return jsonb_build_object('inserted', ins, 'updated', upd, 'withdrawn', wd, 'recorded_changes', chg, 'unchanged', same);
end $$;

create or replace function public.sync_jira_suggestions(p_user uuid, p_site text, p_date date, p_items jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  it jsonb; s public.timesheet_suggestions;
  ids text[] := '{}';
  ins int := 0; upd int := 0; wd int := 0; chg int := 0; same int := 0; gone_acc int := 0;
  ext text; kind text; ikey text; jkey text; ttl text; tk text; ds text; st time; en time; dur int; pj uuid; at_ts timestamptz; src timestamptz;
  chg_json jsonb;
begin
  if p_user is null or not exists (select 1 from public.profiles where id = p_user and active and tracks_time) then raise exception 'Not allowed.'; end if;
  if p_site is null or length(p_site) not between 1 and 100 then raise exception 'Invalid site.'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) > 300 then raise exception 'Invalid suggestion list.'; end if;
  perform pg_advisory_xact_lock(hashtextextended('stl:suggestions:' || p_user::text, 0));
  if not exists (select 1 from public.calendar_connections
                 where user_id = p_user and provider = 'jira' and connection_status = 'active') then
    raise exception 'SUGGESTION_CONNECTION_CHANGED: This source was disconnected or needs reconnection. Refresh Connected accounts before importing again.';
  end if;

  for it in select * from jsonb_array_elements(p_items) loop
    ext  := nullif(btrim(it->>'external_id'), '');
    kind := it->>'kind';
    ikey := nullif(btrim(it->>'issue_key'), '');
    jkey := upper(nullif(btrim(it->>'jira_project_key'), ''));
    if ext is null or length(ext) > 1024 or kind not in ('worklog', 'activity') then continue; end if;
    if ikey is not null and ikey !~ '^[A-Za-z][A-Za-z0-9_]+-[0-9]+$' then continue; end if;
    if kind = 'worklog' then
      st := (it->>'start_time')::time; en := (it->>'end_time')::time;
      if st is null or en is null or en <= st then continue; end if;
      dur := (extract(epoch from (en - st)) / 60)::int;
    else
      st := null; en := null; dur := null;
    end if;
    ids := ids || ext;
    ttl := left(coalesce(it->>'title', ''), 300);
    tk := left(coalesce(it->>'task', ''), 200);
    ds := left(coalesce(it->>'description', ''), 1000);
    at_ts := nullif(it->>'activity_at', '')::timestamptz;
    src := nullif(it->>'source_updated', '')::timestamptz;
    pj := null;
    if jkey is not null then
      select m.project_id into pj from public.jira_project_mappings m where m.site_id = p_site and m.jira_project_key = jkey;
      if pj is not null and not public._can_log_to_project(p_user, pj) then pj := null; end if;
    end if;

    select * into s from public.timesheet_suggestions
     where user_id = p_user and provider = 'jira' and source_calendar_id = p_site and external_event_id = ext for update;
    if not found then
      insert into public.timesheet_suggestions(user_id, provider, source_calendar_id, external_event_id, event_title, suggested_project_id, candidate_project_ids,
                                               task, description, work_date, start_time, end_time, suggested_duration_minutes, source_updated_at,
                                               source_kind, issue_key, activity_at)
      values (p_user, 'jira', p_site, ext, ttl, pj, '{}', tk, ds, p_date, st, en, dur, src, kind, ikey, at_ts);
      ins := ins + 1;
    elsif s.status in ('pending', 'withdrawn') then
      if s.status = 'withdrawn' or (s.work_date, s.start_time, s.end_time, s.event_title, s.suggested_project_id, s.activity_at, s.task, s.description)
         is distinct from (p_date, st, en, ttl, pj, at_ts, tk, ds) then
        update public.timesheet_suggestions
           set work_date = p_date, start_time = st, end_time = en, suggested_duration_minutes = dur, event_title = ttl,
               suggested_project_id = pj, candidate_project_ids = '{}', source_updated_at = src, source_kind = kind, issue_key = ikey, activity_at = at_ts,
               status = 'pending', source_change = null, updated_at = now(), task = tk, description = ds
         where id = s.id;
        upd := upd + 1;
      else
        same := same + 1;
      end if;
    else
      -- accepted / dismissed: keep the state; only record what Jira says now
      if (s.work_date, s.start_time, s.end_time, s.event_title) is distinct from (p_date, st, en, ttl) then
        chg_json := jsonb_build_object('kind', 'changed', 'title', ttl, 'date', p_date,
                                       'start', case when st is null then null else to_char(st, 'HH24:MI') end,
                                       'end',   case when en is null then null else to_char(en, 'HH24:MI') end);
        if s.status = 'accepted' and (s.source_change is null or (s.source_change - 'seen_at') is distinct from chg_json) then
          update public.timesheet_suggestions set source_change = chg_json || jsonb_build_object('seen_at', now()), updated_at = now() where id = s.id;
          chg := chg + 1;
        end if;
      elsif s.source_change is not null then
        update public.timesheet_suggestions set source_change = null, updated_at = now() where id = s.id;
      else
        same := same + 1;
      end if;
    end if;
  end loop;

  -- items of this day and site that Jira no longer returns (worklog deleted or moved, activity gone)
  with gone as (
    select id, status from public.timesheet_suggestions
     where user_id = p_user and provider = 'jira' and source_calendar_id = p_site and work_date = p_date
       and status in ('pending', 'accepted') and not (external_event_id = any (ids))
     for update
  ), w as (
    update public.timesheet_suggestions t
       set status = case when g.status = 'pending' then 'withdrawn' else t.status end,
           source_change = jsonb_build_object('kind', 'cancelled', 'seen_at', now()), updated_at = now()
      from gone g
     where t.id = g.id and (g.status = 'pending' or t.source_change is null or t.source_change->>'kind' is distinct from 'cancelled')
    returning g.status as was
  )
  select count(*) filter (where was = 'pending'), count(*) filter (where was = 'accepted') into wd, gone_acc from w;
  chg := chg + gone_acc;

  update public.calendar_connections set last_synced_at = now(), updated_at = now()
   where user_id = p_user and provider = 'jira' and connection_status = 'active';

  return jsonb_build_object('inserted', ins, 'updated', upd, 'withdrawn', wd, 'recorded_changes', chg, 'unchanged', same);
end $$;

create or replace function public.calendar_connection_remove(p_user uuid, p_provider text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare n int; left_behind int := 0;
begin
  -- Serialise with an import already in progress: it must finish before pending data is erased.
  perform pg_advisory_xact_lock(hashtextextended('stl:suggestions:' || p_user::text, 0));
  delete from public.timesheet_suggestions where user_id = p_user and provider = p_provider and status <> 'accepted';
  if p_provider = 'google_calendar' then
    -- nothing reached Google for these: drop them
    delete from public.leave_calendar_events where user_id = p_user and google_event_id is null;
    -- these ARE in the person's calendar and can no longer be removed by this app
    update public.leave_calendar_events
       set sync_status = 'orphaned', last_error = 'disconnected', next_attempt_at = null, locked_at = null
     where user_id = p_user and google_event_id is not null and work_date >= public.org_today();
    get diagnostics left_behind = row_count;
  end if;
  delete from public.calendar_connections where user_id = p_user and provider = p_provider;
  get diagnostics n = row_count;
  delete from public.calendar_oauth_transactions where user_id = p_user and provider = p_provider;
  if n > 0 then
    insert into public.audit_logs(actor_id, actor_name, action, detail)
    values (p_user, (select full_name from public.profiles where id = p_user),
            case when p_provider = 'google_calendar' then 'Google Calendar disconnected' else 'Integration disconnected' end,
            case when p_provider = 'google_calendar'
                 then format('Stored calendar credentials were deleted. Timesheet entries were kept. %s upcoming leave event(s) remain in the employee''s own Google Calendar.', left_behind)
                 else 'Stored credentials were deleted.' end);
  end if;
  return n > 0;
end $$;

create or replace function public.integration_connection_remove(p_user uuid, p_provider text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  if p_provider <> 'jira' then raise exception 'Unknown integration.'; end if;
  -- Serialise with an import already in progress: it must finish before pending data is erased.
  perform pg_advisory_xact_lock(hashtextextended('stl:suggestions:' || p_user::text, 0));
  delete from public.timesheet_suggestions where user_id = p_user and provider = p_provider and status <> 'accepted';
  delete from public.calendar_connections where user_id = p_user and provider = p_provider;
  get diagnostics n = row_count;
  delete from public.calendar_oauth_transactions where user_id = p_user and provider = p_provider;
  if n > 0 then
    insert into public.audit_logs(actor_id, actor_name, action, detail)
    values (p_user, (select full_name from public.profiles where id = p_user), 'Jira disconnected',
            'Stored Jira credentials were deleted. Timesheet entries were kept.');
  end if;
  return n > 0;
end $$;

-- Keep existing authenticated / service-role boundaries, including update 0025.
revoke all on function public.accept_timesheet_suggestion(uuid,uuid,text,text,time,time,int,text) from public, anon;
grant execute on function public.accept_timesheet_suggestion(uuid,uuid,text,text,time,time,int,text) to authenticated;
revoke all on function public.sync_timesheet_suggestions(uuid,text,text,date,jsonb),
  public.sync_jira_suggestions(uuid,text,date,jsonb), public.calendar_connection_remove(uuid,text),
  public.integration_connection_remove(uuid,text) from public, anon, authenticated;
grant execute on function public.sync_timesheet_suggestions(uuid,text,text,date,jsonb),
  public.sync_jira_suggestions(uuid,text,date,jsonb), public.calendar_connection_remove(uuid,text),
  public.integration_connection_remove(uuid,text) to service_role;
commit;
