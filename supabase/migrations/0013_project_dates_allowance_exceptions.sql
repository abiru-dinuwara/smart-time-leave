-- =====================================================================
-- 0013 — Project-date warnings and recorded allowance exceptions (UPDATE 0013)
--
-- PREREQUISITES
--   * 0001 … 0012 applied (0012 = 0012_qa_remediation_security_stability.sql).
--     This file STOPS, changing nothing, if 0012 is missing or if 0013 has
--     already been applied.
--   * Take a backup first and rehearse on a staging copy.
--
-- One transaction: it either all applies or nothing changes.
-- Never edits 0001–0012. No table is dropped, no row is deleted or rewritten,
-- no approved leave or timesheet is recalculated, and no account is changed.
--
-- WHAT CHANGES
--   1. Work outside a project's planned dates (BUG-005 / STLA-097).
--      time_entries gains outside_dates_note. A new entry, or an entry whose
--      date or project changes, dated before the project's start date or after
--      its deadline now needs a short explanation (10–300 characters). The
--      work is still accepted, because legitimate work can fall outside the
--      plan; the project manager is notified so they can review it.
--      Entries inside the planned dates (or on projects without dates) are
--      unaffected. Existing entries are not touched.
--   2. Allowance reductions below committed leave (BUG-004 / STLA-084).
--      save_leave_policies(jsonb, boolean): HR / CHRO. If any proposed
--      allowance is below what someone already has approved + pending, the
--      save is REFUSED unless p_ack_impact is true; when it is true, the
--      authorised exception (who, which leave type, year, how many people,
--      highest committed days) is written to the audit log. Approved leave is
--      never changed. The original save_leave_policies(jsonb) is unchanged.
-- =====================================================================

begin;

-- =====================================================================
-- 0. Pre-flight
-- =====================================================================
do $pre$
begin
  if to_regprocedure('public.remove_holiday(uuid,text,boolean)') is null then
    raise exception 'UPDATE 0013 STOPPED — nothing was changed. Apply 0012_qa_remediation_security_stability.sql first.';
  end if;
  if to_regprocedure('public.save_leave_policies(jsonb,boolean)') is not null then
    raise exception 'UPDATE 0013 STOPPED — nothing was changed. 0013 has already been applied to this database.';
  end if;
end $pre$;

-- =====================================================================
-- 1. Work outside a project's planned dates (BUG-005)
-- =====================================================================
-- "if not exists": the 0013 rollback keeps this column (and its explanations).
alter table public.time_entries add column if not exists outside_dates_note text;
do $col$
begin
  if not exists (select 1 from pg_constraint where conname = 'time_entries_outside_dates_note_len') then
    alter table public.time_entries add constraint time_entries_outside_dates_note_len
      check (outside_dates_note is null or char_length(outside_dates_note) <= 300);
  end if;
end $col$;

-- time_entries uses column-level privileges (0003): the employee may write the explanation.
grant insert (outside_dates_note), update (outside_dates_note) on public.time_entries to authenticated;

comment on column public.time_entries.outside_dates_note is
  'Explanation given when the work date is outside the project''s planned start date / deadline (update 0013). Shown to the approver and the project manager.';

create or replace function public.time_entries_project_dates()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  pr   public.projects;
  note text := nullif(btrim(coalesce(new.outside_dates_note, '')), '');
  outside boolean;
begin
  -- Only new work, or a changed date / project, is checked. Status changes made by
  -- submission, approval or corrections never re-trigger the rule.
  if tg_op = 'UPDATE'
     and new.work_date is not distinct from old.work_date
     and new.project_id is not distinct from old.project_id
     and new.outside_dates_note is not distinct from old.outside_dates_note then
    return new;
  end if;

  select * into pr from public.projects where id = new.project_id;
  outside := found and ((pr.start_date is not null and new.work_date < pr.start_date)
                     or (pr.deadline   is not null and new.work_date > pr.deadline));

  if not outside then
    new.outside_dates_note := null;   -- nothing to explain
    return new;
  end if;

  if note is null or char_length(note) < 10 then
    raise exception 'OUTSIDE_PROJECT_DATES: % is outside the planned dates of project % (%). Add a short explanation (at least 10 characters) so the project manager can review it.',
      new.work_date, pr.code,
      concat_ws(' ', case when pr.start_date is not null then 'starts ' || pr.start_date end,
                     case when pr.deadline   is not null then 'deadline ' || pr.deadline end);
  end if;
  new.outside_dates_note := note;

  -- Let the project manager review it (never notify someone about their own entry).
  if pr.pm_id is not null and pr.pm_id is distinct from new.user_id
     and (tg_op = 'INSERT' or new.outside_dates_note is distinct from old.outside_dates_note
          or new.work_date is distinct from old.work_date or new.project_id is distinct from old.project_id) then
    perform public._notify(pr.pm_id, 'info',
      format('%s logged work on %s for %s, outside the planned project dates. Reason: %s',
             (select full_name from public.profiles where id = new.user_id), new.work_date, pr.code, note),
      '/projects/' || pr.id);
  end if;
  return new;
end $$;
revoke all on function public.time_entries_project_dates() from public, anon, authenticated;

create trigger time_entries_project_dates before insert or update on public.time_entries
  for each row execute function public.time_entries_project_dates();

-- =====================================================================
-- 2. Allowance reductions below committed leave (BUG-004)
-- =====================================================================
create or replace function public.save_leave_policies(p_policies jsonb, p_ack_impact boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare
  r record;
  n int := 0;
begin
  if not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can save leave policies.';
  end if;
  for r in select * from public.leave_policy_impact(p_policies) loop
    n := n + 1;
    if not coalesce(p_ack_impact, false) then
      raise exception 'ALLOWANCE_BELOW_COMMITTED: % person(s) already have more % leave approved or pending in % than the proposed % day(s) (up to % days). Nothing was saved. Confirm this as an authorised exception to continue.',
        r.employees_over, r.type, r.year, r.proposed, r.max_committed;
    end if;
    perform public._audit('Leave allowance exception authorised',
      format('%s %s: allowance set to %s day(s) while %s person(s) already have up to %s day(s) approved or pending. Approved leave is unchanged; new requests over the allowance will be refused.',
             r.type, r.year, r.proposed, r.employees_over, r.max_committed));
  end loop;
  perform public.save_leave_policies(p_policies);
end $$;
revoke all on function public.save_leave_policies(jsonb, boolean) from public, anon;
grant execute on function public.save_leave_policies(jsonb, boolean) to authenticated;

do $sum$
begin
  raise notice 'UPDATE 0013 applied: work outside planned project dates needs an explanation and notifies the project manager; allowance reductions below committed leave need a recorded, authorised exception.';
end $sum$;

commit;

notify pgrst, 'reload schema';
