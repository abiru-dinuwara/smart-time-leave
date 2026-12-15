-- =====================================================================
-- ROLLBACK for 0016_calendar_link.sql  (RECOVERY ONLY)
-- Deploy the previous (0015) application build at the same time.
-- Removes the stored calendar addresses only; no timesheet, leave, project
-- or account data is touched.
-- =====================================================================
begin;

do $pre$
begin
  if to_regclass('public.calendar_links') is null then
    raise exception '0016 ROLLBACK STOPPED — nothing was changed. 0016 is not applied to this database.';
  end if;
end $pre$;

drop table public.calendar_links;

commit;

notify pgrst, 'reload schema';
