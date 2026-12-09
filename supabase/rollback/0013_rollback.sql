-- =====================================================================
-- ROLLBACK for 0013_project_dates_allowance_exceptions.sql  (RECOVERY ONLY)
--
-- Restoring the backup taken before 0013 is the preferred recovery. Deploy the
-- previous (0012) application build at the same time: the 0013 build writes
-- time_entries.outside_dates_note and calls save_leave_policies(jsonb, boolean).
--
-- One transaction. Removes the 0013 trigger and functions. The
-- outside_dates_note column is KEPT (with its explanations) so no data is
-- lost; it is simply no longer required or checked.
-- =====================================================================
begin;

do $pre$
begin
  if to_regprocedure('public.save_leave_policies(jsonb,boolean)') is null then
    raise exception '0013 ROLLBACK STOPPED — nothing was changed. 0013 is not applied to this database.';
  end if;
end $pre$;

drop trigger if exists time_entries_project_dates on public.time_entries;
drop function public.time_entries_project_dates();
drop function public.save_leave_policies(jsonb, boolean);

commit;

notify pgrst, 'reload schema';
