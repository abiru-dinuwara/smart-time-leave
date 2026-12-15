-- =====================================================================
-- 0014 — Profile privacy, read-only notifications, working-day helpers
--        (UPDATE 0014, from the Postman system test run of 2026-12-13)
--
-- PREREQUISITES
--   * 0001 … 0013 applied. This file STOPS, changing nothing, if 0013 is
--     missing or if 0014 has already been applied.
--   * Take a backup first and rehearse on a staging copy.
--
-- One transaction: it either all applies or nothing changes.
-- No table is dropped, no row is deleted or rewritten, no account is changed.
-- No app code change is needed.
--
-- WHAT CHANGES
--   1. Profile privacy (SEC-01 / POL-11, first step).
--      Employees and Team Leaders no longer read every colleague's profile
--      row (e-mail, employee number, department …). They read their own
--      profile and their assigned approver's. None of their screens reads
--      anyone else's profile directly: team clash, approver and dashboard
--      figures come from SECURITY DEFINER functions, which are unaffected.
--      Project Managers, Managers, HR, CHRO, CEO and the System Administrator
--      keep the directory their screens need (project team picker, approvals,
--      employee overview, people management). Narrowing those further is the
--      rest of POL-11 and needs the HR/legal decision first.
--   2. Notifications are read-only apart from "read" (TEST 286).
--      Users could rewrite the text, type and link of their own
--      notifications. Now only the read flag can be changed; deleting your
--      own notifications is unchanged.
--   3. working_days() and is_working_day() follow the configured working
--      week (TEST 110). They still read the legacy column
--      org_settings.working_weekdays (Mon–Fri), not work_days, so they
--      disagreed with System Settings. The app does not call them, but any
--      member could. They now read work_days. Leave and timesheet
--      calculations (employee_leave_days etc.) are not touched.
-- =====================================================================

begin;

-- =====================================================================
-- 0. Pre-flight
-- =====================================================================
do $pre$
begin
  if to_regprocedure('public.save_leave_policies(jsonb,boolean)') is null then
    raise exception 'UPDATE 0014 STOPPED — nothing was changed. Apply 0013_project_dates_allowance_exceptions.sql first.';
  end if;
  if to_regprocedure('public._profile_visible(uuid)') is not null then
    raise exception 'UPDATE 0014 STOPPED — nothing was changed. 0014 has already been applied to this database.';
  end if;
end $pre$;

-- Keep the exact definitions this update replaces, so rollback/0014_rollback.sql
-- restores them on any install path (fresh or upgraded). Not readable by app users.
create table public.update_0014_backup (name text primary key, def text);
revoke all on public.update_0014_backup from public, anon, authenticated;
alter table public.update_0014_backup enable row level security;
insert into public.update_0014_backup(name, def)
select n, pg_get_functiondef(to_regprocedure(n))   -- null = did not exist here
  from unnest(array['public.working_days(date,date)', 'public.is_working_day(date)']) n;

-- =====================================================================
-- 1. Profile privacy
-- =====================================================================
-- SECURITY DEFINER so the policy can look at the caller's own row without
-- recursing into profiles' row-level security.
create function public._profile_visible(p_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.profiles me
     where me.id = auth.uid()
       and me.active
       and me.role <> 'leadership'
       and (   p_id = me.id
            or p_id = me.manager_id
            or me.role not in ('employee', 'leader')));
$$;
revoke all on function public._profile_visible(uuid) from public, anon;
grant execute on function public._profile_visible(uuid) to authenticated;

drop policy profiles_read on public.profiles;
-- Own row always (also for a deactivated account, so sign-in can explain it).
create policy profiles_read on public.profiles for select to authenticated
  using (id = auth.uid() or public._profile_visible(id));

-- =====================================================================
-- 2. Notifications: only the read flag is writable
-- =====================================================================
revoke update on public.notifications from anon, authenticated;
grant update (read) on public.notifications to authenticated;

-- =====================================================================
-- 3. Working-day helpers follow System Settings → working week
-- =====================================================================
create or replace function public.working_days(p_start date, p_end date)
returns integer
language plpgsql
stable
set search_path = ''
as $$
declare wd smallint[];
begin
  if p_end < p_start then return 0; end if;
  if p_end - p_start > 400 then raise exception 'Leave period is too long.'; end if;
  select coalesce(work_days, '{1,2,3,4,5}') into wd from public.org_settings;
  return (select count(*)::int
            from generate_series(p_start::timestamp, p_end::timestamp, interval '1 day') g
           where extract(isodow from g)::smallint = any (coalesce(wd, '{1,2,3,4,5}'))
             and not exists (select 1 from public.holidays h where h.holiday_date = g::date));
end $$;

create or replace function public.is_working_day(p_date date)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select extract(isodow from p_date)::smallint = any (coalesce((select work_days from public.org_settings), '{1,2,3,4,5}'))
     and not exists (select 1 from public.holidays h where h.holiday_date = p_date);
$$;

insert into public.audit_logs(actor_name, action, detail)
values ('Database operator', 'Update 0014 applied',
        'Profile directory limited for Employees and Team Leaders; notifications read-only except the read flag; working_days()/is_working_day() follow the configured working week.');

do $sum$
begin
  raise notice 'UPDATE 0014 applied: profile privacy for Employees and Team Leaders, read-only notifications, working-day helpers follow System Settings.';
end $sum$;

commit;

notify pgrst, 'reload schema';
