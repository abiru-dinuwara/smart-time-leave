-- =====================================================================
-- 0018 — Leave assistant: schedule-aware calendar and project milestones
--        (UPDATE 0018)
--
-- PREREQUISITES
--   * 0001 … 0014 applied. This file STOPS, changing nothing, if 0014 or
--     leave_request_preview() (0011) is missing, or if 0018 has already been
--     applied. Works with either project-visibility variant (see below).
--   * Take a backup first and rehearse on a staging copy.
--
-- One transaction: it either all applies or nothing changes.
-- Purely additive: no table is altered, no row is rewritten or deleted, no
-- existing function is replaced, no approved or pending leave is
-- recalculated and no account is changed. Existing projects and their
-- deadlines (projects.deadline) are untouched, and no milestone is created
-- for any project: release dates are never invented or copied from deadlines.
--
-- WHAT CHANGES
--   1. leave_assist_calendar(days)  (new, read-only)
--      Gives the leave assistant the signed-in employee's OWN working
--      calendar for the next N days (default 730, at most 800), built from
--      the same functions the leave workflow uses:
--        get_employee_work_schedule()  → company schedule, or the employee's
--                                         latest effective-dated override,
--                                         evaluated separately for every date
--        employee_session_minutes()    → morning / afternoon minutes
--        holidays                      → company holidays
--      A date is a working day when the schedule includes that weekday AND it
--      is not a holiday — exactly is_work_day(). The assistant uses this only
--      to find dates ("next working day", "N working days after …"). The
--      amounts and balances it shows come from the existing
--      leave_request_preview(), and submitting still runs every database
--      check (leave_before_write, _assert_leave_balance).
--   2. project_milestones  (new table) + can_edit_project_plan()
--      A small list of dated, typed milestones per project (release, launch,
--      go-live, delivery, handover, other) so "after the PAY release" can
--      refer to the real release date instead of the project deadline.
--      Who can do what is enforced here, not only in the screens:
--        read   — whoever can read the project: the policy asks the projects table
--                 itself (its own row-level security, whichever variant is installed:
--                 every member, or the five-day variant's can_read_project())
--        write  — only the Project Manager who manages that project
--                 (the same rule that lets a PM edit the project's deadline).
--                 HR, CHRO, CEO, System Administrator, team members and
--                 other PMs are read-only or have no access.
--      Changes are audited. Milestones cannot be added to archived projects.
-- =====================================================================

begin;

-- =====================================================================
-- 0. Pre-flight
-- =====================================================================
do $pre$
begin
  if to_regprocedure('public._profile_visible(uuid)') is null then
    raise exception 'UPDATE 0018 STOPPED — nothing was changed. Apply 0014_privacy_notifications_working_days.sql first.';
  end if;
  if to_regprocedure('public.leave_request_preview(public.leave_type,date,date,text,uuid)') is null then
    raise exception 'UPDATE 0018 STOPPED — nothing was changed. leave_request_preview() is missing: apply 0011_qa_validation_integrity.sql first.';
  end if;
  if to_regprocedure('public.leave_assist_calendar(integer)') is not null then
    raise exception 'UPDATE 0018 STOPPED — nothing was changed. 0018 has already been applied to this database.';
  end if;
end $pre$;

-- =====================================================================
-- 1. The assistant's working calendar (read-only, own schedule only)
-- =====================================================================
-- Returns
--   from, to   : first and last date covered (from = today in the company time zone)
--   scheduled  : [[date, morning_minutes, afternoon_minutes], …] for every date whose
--                weekday is in the employee's schedule ON THAT DATE (holidays are
--                still listed here; they are removed by `holidays` below)
--   holidays   : [{date, name}, …] inside the range
--   policies   : [{type, days_per_year}, …] the leave allowances as configured
--                (days_per_year null = explicitly unlimited). It lets the assistant
--                tell "unlimited" apart from "no allowance data at all".
create or replace function public.leave_assist_calendar(p_days integer default 730)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  d0    date := public.org_today();
  d1    date;
  sched jsonb;
  hols  jsonb;
  pols  jsonb;
begin
  if me is null or not public.is_member() or not public._has_personal_workflow(me) then
    raise exception 'Not allowed.';
  end if;
  if p_days is null or p_days < 1 or p_days > 800 then
    raise exception 'Choose a period between 1 and 800 days.';
  end if;
  d1 := d0 + (p_days - 1);

  select coalesce(jsonb_agg(jsonb_build_array(g.d, public.employee_session_minutes(x.s, 'AM'), public.employee_session_minutes(x.s, 'PM')) order by g.d), '[]'::jsonb)
    into sched
    from generate_series(d0, d1, interval '1 day') as gs(ts)
   cross join lateral (select gs.ts::date as d) g
   cross join lateral (select public.get_employee_work_schedule(me, g.d) as s) x
   where extract(isodow from g.d)::smallint = any ((x.s).work_days);

  select coalesce(jsonb_agg(jsonb_build_object('date', h.holiday_date, 'name', h.name) order by h.holiday_date), '[]'::jsonb)
    into hols
    from public.holidays h
   where h.holiday_date between d0 and d1;

  select coalesce(jsonb_agg(jsonb_build_object('type', p.type, 'days_per_year', p.days_per_year) order by p.type), '[]'::jsonb)
    into pols
    from public.leave_policies p;

  return jsonb_build_object('from', d0, 'to', d1, 'scheduled', sched, 'holidays', hols, 'policies', pols);
end $$;
revoke all on function public.leave_assist_calendar(integer) from public, anon;
grant execute on function public.leave_assist_calendar(integer) to authenticated;

-- =====================================================================
-- 2. Project milestones
-- =====================================================================
-- A rolled-back 0018 keeps its data in project_milestones_0018_saved (see
-- rollback/0018_rollback.sql). Re-applying 0018 brings that table back.
do $tbl$
begin
  if to_regclass('public.project_milestones_0018_saved') is not null then
    alter table public.project_milestones_0018_saved rename to project_milestones;
    raise notice 'UPDATE 0018: milestones saved by an earlier rollback were restored.';
  else
    create table public.project_milestones (
      id             uuid primary key default gen_random_uuid(),
      project_id     uuid not null references public.projects(id) on delete cascade,
      name           text not null,
      kind           text not null check (kind in ('release', 'launch', 'go_live', 'delivery', 'handover', 'other')),
      milestone_date date not null,
      created_by     uuid references public.profiles(id) on delete set null,
      created_at     timestamptz not null default now(),
      updated_at     timestamptz not null default now(),
      constraint project_milestones_name_len check (char_length(btrim(name)) between 1 and 120),
      constraint project_milestones_date_range check (milestone_date between date '2000-01-01' and date '2100-12-31')
    );
  end if;
end $tbl$;

create index if not exists project_milestones_project_idx on public.project_milestones(project_id, milestone_date);
-- one name per project and type, so "the Beta release" can never mean two rows
create unique index if not exists project_milestones_unique_name on public.project_milestones(project_id, kind, lower(btrim(name)));

comment on table public.project_milestones is
  'Dated, typed project milestones (update 0018). Project deadlines stay in projects.deadline; a release or launch date is only ever what a project manager entered here.';

alter table public.project_milestones enable row level security;
revoke all on public.project_milestones from anon, authenticated;
grant select, delete on public.project_milestones to authenticated;
grant insert (project_id, name, kind, milestone_date), update (name, kind, milestone_date) on public.project_milestones to authenticated;

-- Who may change a project's plan (its milestones): the Project Manager who manages
-- that project. Same rule as the projects_insert / projects_update policies.
-- HR and the CHRO may assign people (can_manage_project) but do not edit project dates.
create or replace function public.can_edit_project_plan(p_project uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(public.is_role('pm')
                  and exists (select 1 from public.projects p where p.id = p_project and p.pm_id = auth.uid()), false)
$$;
revoke all on function public.can_edit_project_plan(uuid) from public, anon;
grant execute on function public.can_edit_project_plan(uuid) to authenticated;

drop policy if exists pms_read on public.project_milestones;
create policy pms_read on public.project_milestones for select to authenticated
  using (public.is_member() and exists (select 1 from public.projects p where p.id = project_id));
drop policy if exists pms_insert on public.project_milestones;
create policy pms_insert on public.project_milestones for insert to authenticated
  with check (public.can_edit_project_plan(project_id));
drop policy if exists pms_update on public.project_milestones;
create policy pms_update on public.project_milestones for update to authenticated
  using (public.can_edit_project_plan(project_id)) with check (public.can_edit_project_plan(project_id));
drop policy if exists pms_delete on public.project_milestones;
create policy pms_delete on public.project_milestones for delete to authenticated
  using (public.can_edit_project_plan(project_id));

-- Validation. SECURITY DEFINER only so it can read the project's status; it changes
-- nothing but the row being written.
create or replace function public.project_milestones_before_write()
returns trigger language plpgsql security definer set search_path = '' as $$
declare pr public.projects;
begin
  if tg_op = 'UPDATE' and new.project_id is distinct from old.project_id then
    raise exception 'A milestone cannot be moved to another project. Delete it and add it to the other project.';
  end if;
  new.name := btrim(coalesce(new.name, ''));
  perform public._check_text('The milestone name', new.name, 120, true);
  select * into pr from public.projects where id = new.project_id;
  if not found then raise exception 'Project not found.'; end if;
  if pr.status <> 'active' then
    raise exception 'Project % is archived. Reactivate it before changing its milestones.', pr.code;
  end if;
  if tg_op = 'INSERT' then
    new.created_by := auth.uid();
    new.created_at := now();
  else
    new.created_by := old.created_by;
    new.created_at := old.created_at;
  end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists project_milestones_validate on public.project_milestones;
create trigger project_milestones_validate before insert or update on public.project_milestones
  for each row execute function public.project_milestones_before_write();

create or replace function public.project_milestones_audit()
returns trigger language plpgsql security definer set search_path = '' as $$
declare code text;
begin
  select p.code into code from public.projects p where p.id = coalesce(new.project_id, old.project_id);
  if tg_op = 'INSERT' then
    perform public._audit('Project milestone added', format('%s — %s (%s) on %s', code, new.name, new.kind, new.milestone_date));
  elsif tg_op = 'UPDATE' then
    if (old.name, old.kind, old.milestone_date) is distinct from (new.name, new.kind, new.milestone_date) then
      perform public._audit('Project milestone changed',
        format('%s — %s (%s) on %s → %s (%s) on %s', code, old.name, old.kind, old.milestone_date, new.name, new.kind, new.milestone_date));
    end if;
  else
    perform public._audit('Project milestone removed', format('%s — %s (%s) on %s', code, old.name, old.kind, old.milestone_date));
  end if;
  return null;
end $$;
drop trigger if exists project_milestones_audit on public.project_milestones;
create trigger project_milestones_audit after insert or update or delete on public.project_milestones
  for each row execute function public.project_milestones_audit();

revoke all on function public.project_milestones_before_write() from public, anon, authenticated;
revoke all on function public.project_milestones_audit() from public, anon, authenticated;

insert into public.audit_logs(actor_name, action, detail)
values ('Database operator', 'Update 0018 applied',
        'Leave assistant calendar (leave_assist_calendar) and project milestones (project_milestones, can_edit_project_plan) added.');

do $sum$
begin
  raise notice 'UPDATE 0018 applied: leave_assist_calendar() and project_milestones. No existing data was changed.';
end $sum$;

commit;

notify pgrst, 'reload schema';
