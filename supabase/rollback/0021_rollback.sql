-- =====================================================================
-- Rollback for 0021 — removes the Atlassian personal data reporting support (column + functions).
-- STOPS, changing nothing, if 0021 is not applied. Connections, tokens and entries are not touched.
-- Deploy the previous app build FIRST: the 0021 app build calls these functions weekly.
-- If Atlassian "Distribution" is set to Sharing, re-apply 0021 (or report accounts another way): sharing
-- with "stores personal data = Yes" requires the Personal Data Reporting API to be in use.
-- =====================================================================
begin;
do $pre$
begin
  if to_regprocedure('public.jira_privacy_accounts()') is null then
    raise exception '0021 ROLLBACK STOPPED — nothing was changed. 0021 is not applied.';
  end if;
end $pre$;
drop function if exists public.jira_privacy_audit(text, text);
drop function if exists public.jira_personal_data_refreshed(uuid, text);
drop function if exists public.jira_privacy_accounts();
alter table public.calendar_connections drop column personal_data_refreshed_at;
commit;
