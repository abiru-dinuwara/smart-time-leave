-- =====================================================================
-- 0019 — Google Calendar connection and timesheet suggestions (UPDATE 0019)
--
-- PREREQUISITES
--   * 0001 … 0018 applied. This file STOPS, changing nothing, if 0018 is
--     missing or if 0019 has already been applied.
--   * Take a backup first and rehearse on a staging copy.
--
-- One transaction. It only ADDS tables and functions. No existing table, row,
-- function or permission is changed.
--
-- WHAT IT DOES
--   Each employee can connect their OWN Google Calendar (read-only) and ask for
--   timesheet suggestions made from the meetings that have already finished.
--   Nothing is added to a timesheet until the employee accepts it, and nothing
--   is ever submitted or approved automatically.
--
--     calendar_connections          who is connected (account e-mail, status, last sync).
--                                   No secrets. Each person reads only their own row.
--     calendar_connection_secrets   the ENCRYPTED access / refresh tokens. No browser role has
--                                   any privilege on it, and nobody has a policy on it: only the
--                                   server's service key can read it.
--     calendar_oauth_transactions   one short-lived record per "Connect" click (hashed state +
--                                   encrypted PKCE verifier), bound to the signed-in person.
--     timesheet_suggestions         the suggestions. Employees read their own; they change them
--                                   only through accept_timesheet_suggestion() and
--                                   dismiss_timesheet_suggestion().
--
--   Managers, project managers, HR, the CEO and the System Administrator get NO access to
--   any of these tables. They see only the timesheet entries an employee confirms and submits,
--   through the existing approval workflow.
--
--   The server writes suggestions through sync_timesheet_suggestions() and the calendar_*
--   functions, which only the service role can run.
-- =====================================================================
begin;

do $pre$
begin
  if to_regclass('public.project_milestones') is null then
    raise exception 'UPDATE 0019 STOPPED — nothing was changed. Apply 0018_leave_assistant_calendar_milestones.sql first.';
  end if;
  if to_regclass('public.calendar_connections') is not null then
    raise exception 'UPDATE 0019 STOPPED — nothing was changed. 0019 has already been applied to this database.';
  end if;
  if to_regprocedure('public._can_log_to_project(uuid,uuid)') is null or to_regprocedure('public._lock_worktime(uuid)') is null then
    raise exception 'UPDATE 0019 STOPPED — nothing was changed. Earlier updates are missing (_can_log_to_project / _lock_worktime).';
  end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then
    raise exception 'UPDATE 0019 STOPPED — nothing was changed. The service_role database role does not exist.';
  end if;
end $pre$;

-- ---------------------------------------------------------------------
-- Connections (no secrets)
-- ---------------------------------------------------------------------
create table public.calendar_connections (
  id                       uuid primary key default gen_random_uuid(),
  user_id                  uuid not null references public.profiles(id) on delete cascade,
  provider                 text not null check (provider ~ '^[a-z][a-z_]{1,30}$'),
  connected_account_email  text not null check (length(connected_account_email) between 3 and 320),
  external_account_id      text check (external_account_id is null or length(external_account_id) <= 255),
  scopes                   text not null default '' check (length(scopes) <= 1000),
  connection_status        text not null default 'active' check (connection_status in ('active', 'needs_reconnect')),
  status_detail            text check (status_detail is null or status_detail in ('revoked', 'expired', 'missing_permission', 'invalid')),
  last_synced_at           timestamptz,
  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),
  constraint calendar_connections_one_per_provider unique (user_id, provider)
);

alter table public.calendar_connections enable row level security;
revoke all on public.calendar_connections from public, anon, authenticated;
grant select on public.calendar_connections to authenticated;
grant select, insert, update, delete on public.calendar_connections to service_role;
create policy calendar_connections_own on public.calendar_connections
  for select to authenticated using (user_id = auth.uid());

-- ---------------------------------------------------------------------
-- Encrypted credentials: service role only. RLS is on and there is NO policy, so even a
-- role that was granted access by mistake would see nothing.
-- ---------------------------------------------------------------------
create table public.calendar_connection_secrets (
  connection_id           uuid primary key references public.calendar_connections(id) on delete cascade,
  encrypted_access_token  text,
  encrypted_refresh_token text,
  token_expires_at        timestamptz,
  updated_at              timestamptz not null default now()
);
alter table public.calendar_connection_secrets enable row level security;
revoke all on public.calendar_connection_secrets from public, anon, authenticated;
grant select, insert, update, delete on public.calendar_connection_secrets to service_role;

create table public.calendar_oauth_transactions (
  id                      uuid primary key default gen_random_uuid(),
  user_id                 uuid not null references public.profiles(id) on delete cascade,
  provider                text not null check (provider ~ '^[a-z][a-z_]{1,30}$'),
  state_hash              text not null unique check (state_hash ~ '^[0-9a-f]{64}$'),
  encrypted_code_verifier text not null,
  created_at              timestamptz not null default now(),
  expires_at              timestamptz not null,
  consumed_at             timestamptz
);
create index calendar_oauth_transactions_user_idx on public.calendar_oauth_transactions(user_id);
alter table public.calendar_oauth_transactions enable row level security;
revoke all on public.calendar_oauth_transactions from public, anon, authenticated;
grant select, insert, update, delete on public.calendar_oauth_transactions to service_role;

-- ---------------------------------------------------------------------
-- Suggestions (kept across a rollback in a locked table; see rollback/0019_rollback.sql)
-- ---------------------------------------------------------------------
do $mk$
begin
  if to_regclass('public.timesheet_suggestions_0019_saved') is not null then
    alter table public.timesheet_suggestions_0019_saved rename to timesheet_suggestions;
  else
    create table public.timesheet_suggestions (
      id                         uuid primary key default gen_random_uuid(),
      user_id                    uuid not null references public.profiles(id) on delete cascade,
      provider                   text not null check (provider ~ '^[a-z][a-z_]{1,30}$'),
      source_calendar_id         text not null check (length(source_calendar_id) between 1 and 320),
      external_event_id          text not null check (length(external_event_id) between 1 and 1024),
      event_title                text not null default '' check (length(event_title) <= 300),
      suggested_project_id       uuid references public.projects(id) on delete set null,
      candidate_project_ids      uuid[] not null default '{}',
      task                       text not null default '' check (length(task) <= 200),
      description                text not null default '' check (length(description) <= 1000),
      work_date                  date not null,
      start_time                 time not null,
      end_time                   time not null,
      suggested_duration_minutes int  not null check (suggested_duration_minutes > 0),
      self_response              text check (self_response is null or self_response in ('accepted', 'tentative', 'needsAction', 'organizer')),
      status                     text not null default 'pending' check (status in ('pending', 'accepted', 'dismissed', 'withdrawn')),
      accepted_time_entry_id     uuid references public.time_entries(id) on delete set null,
      decided_at                 timestamptz,
      source_updated_at          timestamptz,
      source_change              jsonb,
      created_at                 timestamptz not null default now(),
      updated_at                 timestamptz not null default now(),
      constraint timesheet_suggestions_times_chk check (end_time > start_time),
      constraint timesheet_suggestions_source_uniq unique (user_id, provider, source_calendar_id, external_event_id)
    );
  end if;
end $mk$;

create index if not exists timesheet_suggestions_user_day_idx on public.timesheet_suggestions(user_id, work_date, status);
create index if not exists timesheet_suggestions_project_idx on public.timesheet_suggestions(suggested_project_id);
create unique index if not exists timesheet_suggestions_entry_uniq on public.timesheet_suggestions(accepted_time_entry_id) where accepted_time_entry_id is not null;

alter table public.timesheet_suggestions enable row level security;
revoke all on public.timesheet_suggestions from public, anon, authenticated;
grant select on public.timesheet_suggestions to authenticated;
grant select, insert, update, delete on public.timesheet_suggestions to service_role;
drop policy if exists timesheet_suggestions_own on public.timesheet_suggestions;
create policy timesheet_suggestions_own on public.timesheet_suggestions
  for select to authenticated using (user_id = auth.uid());

-- ---------------------------------------------------------------------
-- Dismiss: the only way an employee changes a suggestion's state besides accepting it.
-- ---------------------------------------------------------------------
create or replace function public.dismiss_timesheet_suggestion(p_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  if auth.uid() is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  update public.timesheet_suggestions
     set status = 'dismissed', decided_at = now(), updated_at = now()
   where id = p_id and user_id = auth.uid() and status = 'pending';
  get diagnostics n = row_count;
  return n = 1;
end $$;
revoke all on function public.dismiss_timesheet_suggestion(uuid) from public, anon;
grant execute on function public.dismiss_timesheet_suggestion(uuid) to authenticated;

-- ---------------------------------------------------------------------
-- Accept: creates an ordinary DRAFT time entry and marks the suggestion accepted, in one
-- transaction. The suggestion row is locked first, so two clicks (or two tabs) can never create
-- two entries. The entry goes through exactly the same triggers as a hand-typed one (project
-- access, editing window, leave overlap, project dates). Nothing is submitted.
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

-- ---------------------------------------------------------------------
-- What the suggestion cards need to know about ONE day of the signed-in person: is it a working
-- day, their scheduled hours and break, and their approved leave sessions. Own data only.
-- ---------------------------------------------------------------------
create or replace function public.timesheet_day_context(p_date date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  uid uuid := auth.uid();
  sch public.work_schedule;
  hol text;
begin
  if uid is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  sch := public.get_employee_work_schedule(uid, p_date);
  select h.name into hol from public.holidays h where h.holiday_date = p_date limit 1;
  return jsonb_build_object(
    'work_day', extract(isodow from p_date)::smallint = any (sch.work_days) and hol is null,
    'holiday', hol,
    'day_start_min', sch.day_start_min, 'break_start_min', sch.break_start_min,
    'break_end_min', sch.break_end_min, 'day_end_min', sch.day_end_min,
    'leave_sessions', coalesce((select jsonb_agg(distinct r.leave_session) from public.leave_time_records r
                                 where r.user_id = uid and r.work_date = p_date and r.status = 'active'), '[]'::jsonb));
end $$;
revoke all on function public.timesheet_day_context(date) from public, anon;
grant execute on function public.timesheet_day_context(date) to authenticated;

-- ---------------------------------------------------------------------
-- Server-only functions (service role). Signed-in users cannot run any of these.
-- ---------------------------------------------------------------------

-- Start a connection attempt: store the HASH of the state and the ENCRYPTED PKCE verifier.
create or replace function public.calendar_oauth_begin(p_user uuid, p_provider text, p_state_hash text, p_verifier_enc text, p_ttl_seconds int default 600)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.profiles where id = p_user and active) then raise exception 'Not allowed.'; end if;
  delete from public.calendar_oauth_transactions
   where user_id = p_user and (expires_at < now() - interval '1 day' or consumed_at is not null or expires_at < now());
  insert into public.calendar_oauth_transactions(user_id, provider, state_hash, encrypted_code_verifier, expires_at)
  values (p_user, p_provider, p_state_hash, p_verifier_enc, now() + make_interval(secs => least(greatest(p_ttl_seconds, 60), 1800)));
end $$;

-- Finish a connection attempt: succeeds ONCE, only for the person who started it, only before it expires.
create or replace function public.calendar_oauth_consume(p_user uuid, p_provider text, p_state_hash text)
returns text language plpgsql security definer set search_path = '' as $$
declare v text;
begin
  update public.calendar_oauth_transactions
     set consumed_at = now()
   where state_hash = p_state_hash and user_id = p_user and provider = p_provider
     and consumed_at is null and expires_at > now()
  returning encrypted_code_verifier into v;
  return v;   -- null when unknown, already used, expired, or started by somebody else
end $$;

-- Save (or replace) a person's connection after a successful consent. A refresh token that Google
-- did not send again is KEPT (p_refresh_enc null). Changing to another Google account withdraws
-- the pending suggestions that came from the old calendar.
create or replace function public.calendar_connection_save(
  p_user uuid, p_provider text, p_email text, p_subject text, p_scopes text,
  p_access_enc text, p_refresh_enc text, p_expires timestamptz)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  cid uuid; old_email text;
begin
  if not exists (select 1 from public.profiles where id = p_user and active and tracks_time) then raise exception 'Not allowed.'; end if;
  select id, connected_account_email into cid, old_email from public.calendar_connections where user_id = p_user and provider = p_provider for update;
  if cid is null then
    insert into public.calendar_connections(user_id, provider, connected_account_email, external_account_id, scopes)
    values (p_user, p_provider, lower(p_email), p_subject, coalesce(p_scopes, '')) returning id into cid;
    insert into public.calendar_connection_secrets(connection_id, encrypted_access_token, encrypted_refresh_token, token_expires_at)
    values (cid, p_access_enc, p_refresh_enc, p_expires);
  else
    update public.calendar_connections
       set connected_account_email = lower(p_email), external_account_id = p_subject, scopes = coalesce(p_scopes, ''),
           connection_status = 'active', status_detail = null, updated_at = now()
     where id = cid;
    insert into public.calendar_connection_secrets(connection_id, encrypted_access_token, encrypted_refresh_token, token_expires_at)
    values (cid, p_access_enc, p_refresh_enc, p_expires)
    on conflict (connection_id) do update
      set encrypted_access_token  = excluded.encrypted_access_token,
          encrypted_refresh_token = coalesce(excluded.encrypted_refresh_token, public.calendar_connection_secrets.encrypted_refresh_token),
          token_expires_at        = excluded.token_expires_at,
          updated_at              = now();
    if old_email is distinct from lower(p_email) then
      update public.timesheet_suggestions
         set status = 'withdrawn', updated_at = now(),
             source_change = jsonb_build_object('kind', 'cancelled', 'seen_at', now())
       where user_id = p_user and provider = p_provider and status = 'pending' and source_calendar_id <> lower(p_email);
    end if;
  end if;
  insert into public.audit_logs(actor_id, actor_name, action, detail)
  values (p_user, (select full_name from public.profiles where id = p_user), 'Google Calendar connected',
          format('Read-only calendar access granted for %s', lower(p_email)));
  return cid;
end $$;

-- The encrypted tokens of one person (the server decrypts them; they never reach a browser).
create or replace function public.calendar_tokens_get(p_user uuid, p_provider text)
returns table (connection_id uuid, account_email text, connection_status text, encrypted_access_token text, encrypted_refresh_token text, token_expires_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select c.id, c.connected_account_email, c.connection_status, s.encrypted_access_token, s.encrypted_refresh_token, s.token_expires_at
    from public.calendar_connections c
    left join public.calendar_connection_secrets s on s.connection_id = c.id
   where c.user_id = p_user and c.provider = p_provider
$$;

-- Store a refreshed access token. A refresh token is replaced only when a new one is given.
create or replace function public.calendar_tokens_update(p_user uuid, p_provider text, p_access_enc text, p_expires timestamptz, p_refresh_enc text default null)
returns boolean language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  update public.calendar_connection_secrets s
     set encrypted_access_token = p_access_enc, token_expires_at = p_expires,
         encrypted_refresh_token = coalesce(p_refresh_enc, s.encrypted_refresh_token), updated_at = now()
    from public.calendar_connections c
   where s.connection_id = c.id and c.user_id = p_user and c.provider = p_provider and c.connection_status = 'active';
  get diagnostics n = row_count;
  return n = 1;
end $$;

-- The authorisation was revoked, expired or lacks the Calendar permission: wipe the stored
-- tokens and ask the person to reconnect.
create or replace function public.calendar_connection_mark(p_user uuid, p_provider text, p_detail text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_detail not in ('revoked', 'expired', 'missing_permission', 'invalid') then raise exception 'Unknown status detail.'; end if;
  update public.calendar_connection_secrets s
     set encrypted_access_token = null, encrypted_refresh_token = null, token_expires_at = null, updated_at = now()
    from public.calendar_connections c
   where s.connection_id = c.id and c.user_id = p_user and c.provider = p_provider;
  update public.calendar_connections
     set connection_status = 'needs_reconnect', status_detail = p_detail, updated_at = now()
   where user_id = p_user and provider = p_provider;
end $$;

-- Disconnect: remove the credentials and the connection, and remove the suggestions that are not
-- part of the timesheet (pending, withdrawn, dismissed). Accepted suggestions stay as the record
-- of where an entry came from. Time entries are never touched.
create or replace function public.calendar_connection_remove(p_user uuid, p_provider text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  delete from public.timesheet_suggestions where user_id = p_user and provider = p_provider and status <> 'accepted';
  delete from public.calendar_connections where user_id = p_user and provider = p_provider;
  get diagnostics n = row_count;
  delete from public.calendar_oauth_transactions where user_id = p_user and provider = p_provider;
  if n > 0 then
    insert into public.audit_logs(actor_id, actor_name, action, detail)
    values (p_user, (select full_name from public.profiles where id = p_user), 'Google Calendar disconnected',
            'Stored calendar credentials were deleted. Timesheet entries were kept.');
  end if;
  return n > 0;
end $$;

-- Import one day of eligible meetings (already filtered by the app) for one person.
--  * the same event (or recurring instance) is never stored twice: the key is
--    person + provider + calendar + event id;
--  * pending suggestions follow the calendar (changed time or title, moved day, revived);
--  * accepted and dismissed suggestions keep their state; when the calendar event changed or
--    disappeared afterwards the change is only RECORDED (source_change) — the timesheet entry is
--    never touched;
--  * pending suggestions of this day whose event is no longer returned are withdrawn.
-- The caller must have fetched the WHOLE day successfully before calling this.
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

-- Only the server's service key may run the server-side functions.
revoke all on function
  public.calendar_oauth_begin(uuid, text, text, text, int),
  public.calendar_oauth_consume(uuid, text, text),
  public.calendar_connection_save(uuid, text, text, text, text, text, text, timestamptz),
  public.calendar_tokens_get(uuid, text),
  public.calendar_tokens_update(uuid, text, text, timestamptz, text),
  public.calendar_connection_mark(uuid, text, text),
  public.calendar_connection_remove(uuid, text),
  public.sync_timesheet_suggestions(uuid, text, text, date, jsonb)
from public, anon, authenticated;
grant execute on function
  public.calendar_oauth_begin(uuid, text, text, text, int),
  public.calendar_oauth_consume(uuid, text, text),
  public.calendar_connection_save(uuid, text, text, text, text, text, text, timestamptz),
  public.calendar_tokens_get(uuid, text),
  public.calendar_tokens_update(uuid, text, text, timestamptz, text),
  public.calendar_connection_mark(uuid, text, text),
  public.calendar_connection_remove(uuid, text),
  public.sync_timesheet_suggestions(uuid, text, text, date, jsonb)
to service_role;

insert into public.audit_logs(actor_name, action, detail)
values ('Database operator', 'Update 0019 applied',
        'Google Calendar connection (calendar_connections, encrypted credentials) and timesheet suggestions (timesheet_suggestions) added.');

do $sum$
begin
  raise notice 'UPDATE 0019 applied: Google Calendar connections and timesheet suggestions. No existing data was changed.';
end $sum$;

commit;

notify pgrst, 'reload schema';
