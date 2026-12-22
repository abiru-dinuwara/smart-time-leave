-- =====================================================================
-- Rollback for 0019 — removes Google Calendar connections and suggestions.
-- STOPS, changing nothing, if 0019 is not applied.
--
--   * Stored Google credentials (calendar_connection_secrets), unfinished connection attempts
--     and connection records are DELETED. Employees reconnect after a re-apply. Revoke the
--     OAuth client in Google Cloud (or have people remove the app at
--     myaccount.google.com/permissions) if the integration is being retired for good.
--   * Timesheet entries created from suggestions are ordinary entries and are NOT touched.
--   * Suggestion rows (their accepted / dismissed state) are KEPT: the table is renamed to
--     timesheet_suggestions_0019_saved and locked (row level security on, no policy, no app
--     privileges). Applying 0019 again renames it back, so dismissed meetings stay dismissed
--     and accepted ones are not suggested twice. To delete them for good, drop that table
--     yourself after checking it (drop table public.timesheet_suggestions_0019_saved;) —
--     this script never does.
--
-- Deploy the previous app build FIRST (or at the same time): the 0019 app build reads these
-- tables and calls these functions. Without them My Profile hides the Google Calendar card and
-- My Timesheet hides Suggested entries; manual timesheets are unaffected.
-- =====================================================================
begin;
do $pre$
begin
  if to_regclass('public.calendar_connections') is null then
    raise exception '0019 ROLLBACK STOPPED — nothing was changed. 0019 is not applied.';
  end if;
end $pre$;

drop function if exists public.accept_timesheet_suggestion(uuid, uuid, text, text, time, time, int, text);
drop function if exists public.dismiss_timesheet_suggestion(uuid);
drop function if exists public.timesheet_day_context(date);
drop function if exists public.sync_timesheet_suggestions(uuid, text, text, date, jsonb);
drop function if exists public.calendar_connection_remove(uuid, text);
drop function if exists public.calendar_connection_mark(uuid, text, text);
drop function if exists public.calendar_tokens_update(uuid, text, text, timestamptz, text);
drop function if exists public.calendar_tokens_get(uuid, text);
drop function if exists public.calendar_connection_save(uuid, text, text, text, text, text, text, timestamptz);
drop function if exists public.calendar_oauth_consume(uuid, text, text);
drop function if exists public.calendar_oauth_begin(uuid, text, text, text, int);

drop table public.calendar_connection_secrets;
drop table public.calendar_oauth_transactions;
drop table public.calendar_connections;

drop policy if exists timesheet_suggestions_own on public.timesheet_suggestions;
revoke all on public.timesheet_suggestions from anon, authenticated, service_role;
alter table public.timesheet_suggestions rename to timesheet_suggestions_0019_saved;

insert into public.audit_logs(actor_name, action, detail)
values ('Database operator', 'Update 0019 rolled back',
        'Google Calendar connections and stored credentials were deleted. Suggestion records were kept in timesheet_suggestions_0019_saved.');
commit;
notify pgrst, 'reload schema';
