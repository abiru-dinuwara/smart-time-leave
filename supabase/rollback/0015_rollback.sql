-- =====================================================================
-- ROLLBACK for 0015_phase1_exports_reminders_capacity.sql  (RECOVERY ONLY)
--
-- Restoring the backup taken before 0015 is the preferred recovery. Deploy the
-- previous (0014) application build at the same time: the 0015 build calls the
-- functions removed here and reads the reminder settings.
--
-- One transaction. Removes the 0015 functions, the reminder log and the
-- reminder settings columns. No timesheet, leave, project or account data is
-- touched; only the reminder history (who was reminded when) is lost.
-- =====================================================================
begin;

do $pre$
begin
  if to_regprocedure('public.capacity_forecast(date,date,text,uuid)') is null then
    raise exception '0015 ROLLBACK STOPPED — nothing was changed. 0015 is not applied to this database.';
  end if;
end $pre$;

drop function public.record_reminder(uuid, text, date, text, text, text, text, text);
drop function public.reminders_due(date);
drop function public.save_reminder_settings(boolean, integer, boolean, boolean, integer);
drop table public.reminder_log;
alter table public.org_settings
  drop constraint org_settings_reminder_hour_chk,
  drop constraint org_settings_reminder_wait_chk,
  drop column reminders_enabled,
  drop column reminder_hour,
  drop column reminder_email,
  drop column reminder_slack,
  drop column approval_reminder_hours;
drop function public.project_effort_export(date, date);
drop function public.leave_balances_export(integer);
drop function public.payroll_export(date, date);
drop function public.capacity_forecast(date, date, text, uuid);

commit;

notify pgrst, 'reload schema';
