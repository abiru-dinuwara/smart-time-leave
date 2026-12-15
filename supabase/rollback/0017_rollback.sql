-- =====================================================================
-- ROLLBACK for 0017_calendar_feed.sql  (RECOVERY ONLY)
-- Deploy the previous (0016) application build at the same time.
-- Removes the private calendar links only; no leave, timesheet or account data is touched.
-- =====================================================================
begin;

do $pre$
begin
  if to_regclass('public.calendar_feeds') is null then
    raise exception '0017 ROLLBACK STOPPED — nothing was changed. 0017 is not applied to this database.';
  end if;
end $pre$;

drop function public.calendar_feed(text);
drop function public.revoke_calendar_feed();
drop function public.rotate_calendar_feed();
drop table public.calendar_feeds;

commit;

notify pgrst, 'reload schema';
