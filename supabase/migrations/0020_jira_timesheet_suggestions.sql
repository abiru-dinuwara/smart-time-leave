-- =====================================================================
-- UPDATE 0020 — JIRA CLOUD CONNECTION AND JIRA TIMESHEET SUGGESTIONS
-- Run this file ON ITS OWN, after 0019. Additive: no data is deleted or rewritten, and
-- everything 0019 does for Google Calendar keeps working exactly as before.
--
-- Reuses the 0019 integration tables (calendar_connections, calendar_connection_secrets,
-- calendar_oauth_transactions, timesheet_suggestions) and their generic server-side functions
-- (calendar_oauth_begin / consume, calendar_tokens_get / update, calendar_connection_mark).
-- Adds:
--   * Jira site columns on calendar_connections (which Jira site the person works in);
--   * suggestion kinds: meeting (Google), worklog (Jira, with a recorded duration) and
--     activity (Jira task activity, NO time: the person must confirm one);
--   * jira_project_mappings: Jira project key (per Jira site) -> internal project;
--   * server-only functions integration_connection_save / _remove and sync_jira_suggestions;
--   * employee functions select_jira_site, set / remove_jira_project_mapping, jira_sites_for_mapping;
--   * accept_timesheet_suggestion: same behaviour, but the audit text and the "gone" message
--     name the right source. Google behaviour and error codes are unchanged.
-- Rollback: supabase/rollback/0020_rollback.sql
-- =====================================================================
begin;

do $pre$
begin
  if to_regclass('public.calendar_connections') is null or to_regclass('public.timesheet_suggestions') is null then
    raise exception 'UPDATE 0020 STOPPED — nothing was changed. Apply 0019_google_calendar_timesheet_suggestions.sql first.';
  end if;
  if to_regclass('public.jira_project_mappings') is not null then
    raise exception 'UPDATE 0020 STOPPED — nothing was changed. 0020 has already been applied to this database.';
  end if;
  if to_regprocedure('public.can_manage_project(uuid)') is null or to_regprocedure('public._can_log_to_project(uuid,uuid)') is null then
    raise exception 'UPDATE 0020 STOPPED — nothing was changed. Earlier updates are missing (can_manage_project / _can_log_to_project).';
  end if;
end $pre$;

-- ---------------------------------------------------------------------
-- 1. Which Jira site a connection works in
-- ---------------------------------------------------------------------
alter table public.calendar_connections
  add column site_id   text check (site_id   is null or length(site_id)   between 1 and 100),
  add column site_name text check (site_name is null or length(site_name) <= 200),
  add column site_url  text check (site_url  is null or length(site_url)  <= 300),
  add column sites     jsonb not null default '[]'::jsonb
         check (jsonb_typeof(sites) = 'array' and jsonb_array_length(sites) <= 50);

-- ---------------------------------------------------------------------
-- 2. Suggestion kinds. A Jira "activity" suggestion has no times: nothing is invented.
-- ---------------------------------------------------------------------
alter table public.timesheet_suggestions
  add column source_kind text not null default 'meeting' check (source_kind in ('meeting', 'worklog', 'activity')),
  add column issue_key   text check (issue_key is null or issue_key ~ '^[A-Za-z][A-Za-z0-9_]+-[0-9]+$'),
  add column activity_at timestamptz;

alter table public.timesheet_suggestions
  alter column start_time drop not null,
  alter column end_time drop not null,
  alter column suggested_duration_minutes drop not null;

alter table public.timesheet_suggestions drop constraint timesheet_suggestions_times_chk;
alter table public.timesheet_suggestions add constraint timesheet_suggestions_times_chk check (
     (source_kind = 'activity' and start_time is null and end_time is null and suggested_duration_minutes is null)
  or (source_kind <> 'activity' and start_time is not null and end_time is not null and end_time > start_time and suggested_duration_minutes > 0));

create index if not exists timesheet_suggestions_issue_idx on public.timesheet_suggestions(user_id, work_date, issue_key) where issue_key is not null;

-- ---------------------------------------------------------------------
-- 3. Jira project -> internal project (per Jira site)
-- ---------------------------------------------------------------------
create table public.jira_project_mappings (
  id               uuid primary key default gen_random_uuid(),
  site_id          text not null check (length(site_id) between 1 and 100),
  site_name        text not null default '' check (length(site_name) <= 200),
  jira_project_key text not null check (jira_project_key ~ '^[A-Z][A-Z0-9_]{1,19}$'),
  project_id       uuid not null references public.projects(id) on delete cascade,
  created_by       uuid references public.profiles(id) on delete set null,
  created_at       timestamptz not null default now(),
  -- one Jira project of one site belongs to ONE internal project; the same key on another site is separate
  constraint jira_project_mappings_one_per_jira_project unique (site_id, jira_project_key)
);
create index jira_project_mappings_project_idx on public.jira_project_mappings(project_id);

alter table public.jira_project_mappings enable row level security;
revoke all on public.jira_project_mappings from public, anon, authenticated;
grant select on public.jira_project_mappings to authenticated;
grant select on public.jira_project_mappings to service_role;
create policy jira_project_mappings_read on public.jira_project_mappings
  for select to authenticated using (public.can_manage_project(project_id));

-- Sites the signed-in person may map: the sites of their own Jira connection, plus sites already used by a mapping.
create or replace function public.jira_sites_for_mapping()
returns table (site_id text, site_name text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  return query
    select distinct s.sid, s.sname from (
      select x->>'id' as sid, coalesce(nullif(x->>'name', ''), x->>'id') as sname
        from public.calendar_connections c, jsonb_array_elements(c.sites) x
       where c.user_id = auth.uid() and c.provider = 'jira'
      union
      select m.site_id, coalesce(nullif(m.site_name, ''), m.site_id) from public.jira_project_mappings m
    ) s where s.sid is not null order by s.sname;
end $$;

create or replace function public.set_jira_project_mapping(p_project uuid, p_site text, p_key text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  uid uuid := auth.uid();
  k text := upper(btrim(coalesce(p_key, '')));
  sname text;
  mid uuid;
  other text;
begin
  if uid is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not public.can_manage_project(p_project) then raise exception 'You can only manage Jira mappings for projects you manage.'; end if;
  if k !~ '^[A-Z][A-Z0-9_]{1,19}$' then raise exception 'Enter the Jira project KEY (letters and digits, for example PAY).'; end if;
  select s.site_name into sname from public.jira_sites_for_mapping() s where s.site_id = p_site;
  if not found then raise exception 'Choose one of your Jira sites. Connect Jira in My Profile first if none is listed.'; end if;

  insert into public.jira_project_mappings(site_id, site_name, jira_project_key, project_id, created_by)
  values (p_site, sname, k, p_project, uid)
  on conflict (site_id, jira_project_key) do nothing
  returning id into mid;
  if mid is null then
    select p.code into other from public.jira_project_mappings m join public.projects p on p.id = m.project_id
     where m.site_id = p_site and m.jira_project_key = k;
    if exists (select 1 from public.jira_project_mappings m where m.site_id = p_site and m.jira_project_key = k and m.project_id = p_project) then
      raise exception 'JIRA_MAPPING_EXISTS: % on this Jira site is already mapped to this project.', k;
    end if;
    raise exception 'JIRA_MAPPING_CONFLICT: % on this Jira site is already mapped to project %. Remove that mapping first.', k, coalesce(other, 'another project');
  end if;
  insert into public.audit_logs(actor_id, actor_name, action, detail)
  values (uid, (select full_name from public.profiles where id = uid), 'Jira project mapped',
          format('Jira project %s (%s) mapped to project %s', k, sname, (select code from public.projects where id = p_project)));
  return mid;
end $$;

create or replace function public.remove_jira_project_mapping(p_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); m public.jira_project_mappings; n int;
begin
  if uid is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  select * into m from public.jira_project_mappings where id = p_id for update;
  if not found then return false; end if;
  if not public.can_manage_project(m.project_id) then raise exception 'You can only manage Jira mappings for projects you manage.'; end if;
  delete from public.jira_project_mappings where id = p_id;
  get diagnostics n = row_count;
  insert into public.audit_logs(actor_id, actor_name, action, detail)
  values (uid, (select full_name from public.profiles where id = uid), 'Jira project mapping removed',
          format('Jira project %s (%s) no longer mapped to project %s', m.jira_project_key, m.site_name, (select code from public.projects where id = m.project_id)));
  return n = 1;
end $$;

-- ---------------------------------------------------------------------
-- 4. Employee: choose the Jira site (when the Atlassian account has access to several)
-- ---------------------------------------------------------------------
create or replace function public.select_jira_site(p_site text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); c public.calendar_connections; s jsonb;
begin
  if uid is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  select * into c from public.calendar_connections where user_id = uid and provider = 'jira' for update;
  if not found then return false; end if;
  select x into s from jsonb_array_elements(c.sites) x where x->>'id' = p_site limit 1;
  if s is null then raise exception 'That Jira site is not one of the sites your Atlassian account can use.'; end if;
  update public.calendar_connections
     set site_id = s->>'id', site_name = left(coalesce(s->>'name', ''), 200), site_url = left(coalesce(s->>'url', ''), 300), updated_at = now()
   where id = c.id;
  -- suggestions from another site are not this site's work
  update public.timesheet_suggestions
     set status = 'withdrawn', updated_at = now(), source_change = jsonb_build_object('kind', 'cancelled', 'seen_at', now())
   where user_id = uid and provider = 'jira' and status = 'pending' and source_calendar_id <> p_site;
  return true;
end $$;

-- ---------------------------------------------------------------------
-- 5. Server-only functions (service role)
-- ---------------------------------------------------------------------
create or replace function public.integration_connection_save(
  p_user uuid, p_provider text, p_email text, p_subject text, p_scopes text,
  p_access_enc text, p_refresh_enc text, p_expires timestamptz, p_sites jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  cid uuid; old_subject text; old_site text; new_site text; n int; s jsonb;
begin
  if p_provider <> 'jira' then raise exception 'Unknown integration.'; end if;
  if not exists (select 1 from public.profiles where id = p_user and active and tracks_time) then raise exception 'Not allowed.'; end if;
  if p_sites is null or jsonb_typeof(p_sites) <> 'array' or jsonb_array_length(p_sites) > 50 then raise exception 'Invalid site list.'; end if;
  if p_subject is null or length(btrim(p_subject)) = 0 then raise exception 'Missing account id.'; end if;

  select id, external_account_id, site_id into cid, old_subject, old_site
    from public.calendar_connections where user_id = p_user and provider = p_provider for update;

  -- keep the chosen site when it is still available; one site is chosen automatically; several: the person chooses
  new_site := case
    when old_site is not null and old_subject is not distinct from p_subject and exists (select 1 from jsonb_array_elements(p_sites) x where x->>'id' = old_site) then old_site
    when jsonb_array_length(p_sites) = 1 then p_sites->0->>'id'
    else null end;
  s := case when new_site is null then null else (select x from jsonb_array_elements(p_sites) x where x->>'id' = new_site limit 1) end;

  if cid is null then
    insert into public.calendar_connections(user_id, provider, connected_account_email, external_account_id, scopes, site_id, site_name, site_url, sites)
    values (p_user, p_provider, lower(p_email), p_subject, coalesce(p_scopes, ''), new_site, left(s->>'name', 200), left(s->>'url', 300), p_sites)
    returning id into cid;
    insert into public.calendar_connection_secrets(connection_id, encrypted_access_token, encrypted_refresh_token, token_expires_at)
    values (cid, p_access_enc, p_refresh_enc, p_expires);
  else
    update public.calendar_connections
       set connected_account_email = lower(p_email), external_account_id = p_subject, scopes = coalesce(p_scopes, ''),
           connection_status = 'active', status_detail = null, site_id = new_site,
           site_name = left(s->>'name', 200), site_url = left(s->>'url', 300), sites = p_sites, updated_at = now()
     where id = cid;
    insert into public.calendar_connection_secrets(connection_id, encrypted_access_token, encrypted_refresh_token, token_expires_at)
    values (cid, p_access_enc, p_refresh_enc, p_expires)
    on conflict (connection_id) do update
      set encrypted_access_token  = excluded.encrypted_access_token,
          encrypted_refresh_token = coalesce(excluded.encrypted_refresh_token, public.calendar_connection_secrets.encrypted_refresh_token),
          token_expires_at        = excluded.token_expires_at,
          updated_at              = now();
    -- another Atlassian account, or another site: unreviewed suggestions of the old one are withdrawn
    if old_subject is distinct from p_subject or old_site is distinct from new_site then
      update public.timesheet_suggestions
         set status = 'withdrawn', updated_at = now(), source_change = jsonb_build_object('kind', 'cancelled', 'seen_at', now())
       where user_id = p_user and provider = p_provider and status = 'pending'
         and (old_subject is distinct from p_subject or source_calendar_id is distinct from new_site);
      get diagnostics n = row_count;
    end if;
  end if;
  insert into public.audit_logs(actor_id, actor_name, action, detail)
  values (p_user, (select full_name from public.profiles where id = p_user), 'Jira connected',
          format('Read-only Jira access granted for %s%s', lower(p_email), case when new_site is null then ' (site not chosen yet)' else ' on ' || coalesce(s->>'name', 'a Jira site') end));
  return cid;
end $$;

-- Disconnect: credentials and the connection are deleted; suggestions not accepted are removed;
-- accepted ones stay as the record of where an entry came from. Time entries are never touched.
create or replace function public.integration_connection_remove(p_user uuid, p_provider text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  if p_provider <> 'jira' then raise exception 'Unknown integration.'; end if;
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

-- Import one day of Jira work for one person on one Jira site (already filtered by the app).
-- Same rules as sync_timesheet_suggestions: no duplicates (person + provider + site + stable id),
-- pending ones follow Jira, accepted / dismissed ones keep their state and only RECORD a change,
-- pending ones that disappeared are withdrawn. The caller must have fetched the WHOLE day.
-- The internal project comes from jira_project_mappings, and only if the person may log time on it.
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

-- ---------------------------------------------------------------------
-- 6. Accept: identical to 0019 except the audit text and the "gone" message name the right source.
--    Google error codes and behaviour are unchanged (the 0019 tests still pass).
-- ---------------------------------------------------------------------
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
  if s.status = 'withdrawn' then
    if s.provider = 'jira' then raise exception 'SUGGESTION_WITHDRAWN: This Jira item is no longer in Jira for this day (the worklog or activity was removed or moved).'; end if;
    raise exception 'SUGGESTION_WITHDRAWN: This meeting is no longer in your calendar for this day (it was cancelled, declined or moved).';
  end if;

  if p_start is null or p_end is null or p_end <= p_start then
    raise exception 'The end time must be later than the start time.';
  end if;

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
  values (uid, (select full_name from public.profiles where id = uid),
          case when s.provider = 'jira' then 'Jira suggestion accepted' else 'Calendar suggestion accepted' end,
          format('%s %s–%s added to the draft timesheet of %s (not submitted)', left(s.event_title, 80), to_char(p_start, 'HH24:MI'), to_char(p_end, 'HH24:MI'), s.work_date));
  return eid;
end $$;
revoke all on function public.accept_timesheet_suggestion(uuid, uuid, text, text, time, time, int, text) from public, anon;
grant execute on function public.accept_timesheet_suggestion(uuid, uuid, text, text, time, time, int, text) to authenticated;

-- ---------------------------------------------------------------------
-- 7. Privileges
-- ---------------------------------------------------------------------
revoke all on function
  public.jira_sites_for_mapping(), public.set_jira_project_mapping(uuid, text, text), public.remove_jira_project_mapping(uuid), public.select_jira_site(text)
from public, anon;
grant execute on function
  public.jira_sites_for_mapping(), public.set_jira_project_mapping(uuid, text, text), public.remove_jira_project_mapping(uuid), public.select_jira_site(text)
to authenticated;

revoke all on function
  public.integration_connection_save(uuid, text, text, text, text, text, text, timestamptz, jsonb),
  public.integration_connection_remove(uuid, text),
  public.sync_jira_suggestions(uuid, text, date, jsonb)
from public, anon, authenticated;
grant execute on function
  public.integration_connection_save(uuid, text, text, text, text, text, text, timestamptz, jsonb),
  public.integration_connection_remove(uuid, text),
  public.sync_jira_suggestions(uuid, text, date, jsonb)
to service_role;

insert into public.audit_logs(actor_name, action, detail)
values ('Database operator', 'Update 0020 applied',
        'Jira connection (site columns), Jira suggestion kinds (worklog, activity) and Jira project mappings (jira_project_mappings) added.');

commit;
