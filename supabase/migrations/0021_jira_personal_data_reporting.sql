-- =====================================================================
-- UPDATE 0021 — ATLASSIAN PERSONAL DATA REPORTING (Jira)
-- Run this file ON ITS OWN, after 0020. Additive: nothing is deleted or rewritten.
--
-- Atlassian requires an app that stores Atlassian account data (here: the Atlassian account id and e-mail of
-- people who connected Jira) to report those accounts regularly and to erase or refresh the data of accounts
-- that Atlassian says are "closed" or "updated". This adds:
--   * calendar_connections.personal_data_refreshed_at — when the stored account data was last retrieved;
--   * jira_privacy_accounts()           — the Jira accounts to report (server only);
--   * jira_personal_data_refreshed()    — records a refreshed e-mail and the new retrieval time (server only).
-- Erasing a closed account reuses integration_connection_remove (0020).
-- Rollback: supabase/rollback/0021_rollback.sql
-- =====================================================================
begin;

do $pre$
begin
  if to_regprocedure('public.integration_connection_remove(uuid,text)') is null then
    raise exception 'UPDATE 0021 STOPPED — nothing was changed. Apply 0020_jira_timesheet_suggestions.sql first.';
  end if;
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'calendar_connections' and column_name = 'personal_data_refreshed_at') then
    raise exception 'UPDATE 0021 STOPPED — nothing was changed. 0021 has already been applied to this database.';
  end if;
end $pre$;

alter table public.calendar_connections add column personal_data_refreshed_at timestamptz;
update public.calendar_connections set personal_data_refreshed_at = coalesce(updated_at, created_at, now());
alter table public.calendar_connections alter column personal_data_refreshed_at set default now();
alter table public.calendar_connections alter column personal_data_refreshed_at set not null;

create or replace function public.jira_privacy_accounts()
returns table (user_id uuid, account_id text, refreshed_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select c.user_id, c.external_account_id, c.personal_data_refreshed_at
    from public.calendar_connections c
   where c.provider = 'jira' and c.external_account_id is not null and c.external_account_id <> ''
   order by c.created_at
$$;

create or replace function public.jira_personal_data_refreshed(p_user uuid, p_email text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  update public.calendar_connections
     set connected_account_email = case when p_email is not null and length(btrim(p_email)) > 0 then lower(left(btrim(p_email), 300)) else connected_account_email end,
         personal_data_refreshed_at = now(), updated_at = now()
   where user_id = p_user and provider = 'jira';
  get diagnostics n = row_count;
  return n > 0;
end $$;

-- Written without any personal data (no name, e-mail or account id).
create or replace function public.jira_privacy_audit(p_action text, p_detail text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_action not in ('Jira personal data erased', 'Jira personal data refreshed', 'Jira personal data report') then raise exception 'Invalid action.'; end if;
  insert into public.audit_logs(actor_name, action, detail) values ('Atlassian privacy report', p_action, left(coalesce(p_detail, ''), 300));
end $$;

revoke all on function public.jira_privacy_accounts(), public.jira_personal_data_refreshed(uuid, text), public.jira_privacy_audit(text, text) from public, anon, authenticated;
grant execute on function public.jira_privacy_accounts(), public.jira_personal_data_refreshed(uuid, text), public.jira_privacy_audit(text, text) to service_role;

insert into public.audit_logs(actor_name, action, detail)
values ('Database operator', 'Update 0021 applied', 'Atlassian personal data reporting support added for Jira connections.');

commit;
