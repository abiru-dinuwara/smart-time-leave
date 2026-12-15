-- =====================================================================
-- 0016 — Meeting suggestions: each person's private calendar address
--        (UPDATE 0016)
--
-- PREREQUISITES
--   * 0001 … 0015 applied. This file STOPS, changing nothing, if 0015 is
--     missing or if 0016 has already been applied.
--   * Take a backup first and rehearse on a staging copy.
--
-- One transaction. It only ADDS one table. No existing table, row, function
-- or permission is changed.
--
-- WHAT IT DOES
--   Adds public.calendar_links: at most one row per person holding the
--   private iCal address of their own calendar. The app reads it only when
--   that person clicks "Load my meetings" on My Timesheet.
--   The address works like a password for the calendar, so:
--     * only the owner can read, add, change or delete their own row
--       (row-level security); nobody else can, including managers, HR and
--       the System Administrator;
--     * it is never shown back on screen and never written to the audit log;
--     * it must be an https address.
-- =====================================================================
begin;

do $pre$
begin
  if to_regprocedure('public.capacity_forecast(date,date,text,uuid)') is null then
    raise exception 'UPDATE 0016 STOPPED — nothing was changed. Apply 0015_phase1_exports_reminders_capacity.sql first.';
  end if;
  if to_regclass('public.calendar_links') is not null then
    raise exception 'UPDATE 0016 STOPPED — nothing was changed. 0016 has already been applied to this database.';
  end if;
end $pre$;

create table public.calendar_links (
  user_id    uuid primary key references public.profiles(id) on delete cascade,
  ics_url    text not null,
  updated_at timestamptz not null default now(),
  constraint calendar_links_url_chk check (ics_url ~* '^https://' and length(ics_url) <= 2000)
);

alter table public.calendar_links enable row level security;
revoke all on public.calendar_links from public, anon, authenticated;
grant select, insert, update, delete on public.calendar_links to authenticated;

create policy calendar_links_own on public.calendar_links
  for all to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

do $sum$
begin
  raise notice 'UPDATE 0016 applied: calendar_links (private calendar address, owner-only).';
end $sum$;

commit;

notify pgrst, 'reload schema';
