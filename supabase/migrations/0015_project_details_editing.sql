-- =====================================================================
-- 0015 — Project managers edit project details (UPDATE 0015)
--
-- PREREQUISITES
--   * 0001 … 0014 applied. This file STOPS, changing nothing, if 0014 is
--     missing or if 0015 has already been applied.
--   * Take a backup first and rehearse on a staging copy.
--
-- One transaction: it either all applies or nothing changes.
-- No table, column, row or policy is dropped or rewritten; no account is changed.
--
-- WHAT CHANGES
--   The app now lets the project manager who owns a project edit its name,
--   description, start date, deadline, planned hours and earlier hours after
--   creation ("Edit details" on the project page).
--
--   Who may edit is unchanged: RLS policy projects_update (update 0009) still
--   allows an UPDATE only by a Project Manager on a project whose pm_id is
--   their own, and only if pm_id stays their own. HR, the CHRO, the CEO,
--   Managers, Team Leaders, Employees and the System Administrator cannot
--   edit project details (HR and the CHRO still manage the team through
--   assign_project_member / unassign_project_member).
--
--   What may be edited is narrowed. Until now signed-in users held table-wide
--   UPDATE on public.projects, so the owning PM could also rewrite the project
--   code, id and created_at directly through the API. From 0015 the UPDATE
--   privilege covers only:
--     name, description, start_date, deadline, planned_hours, prior_hours, status
--   (status keeps Archive / Reactivate working). The code, id, pm_id and
--   created_at can no longer be changed by app users. SECURITY DEFINER
--   functions and the database operator are not affected.
--
--   The existing rules still apply to every edit: name 1–120 characters,
--   description up to 1,000, deadline not before the start date
--   (projects_validate trigger), hours 0 or more (column checks), and each
--   change is written to the audit log (projects_audit trigger).
--
-- Recovery: supabase/rollback/0015_rollback.sql
-- =====================================================================

begin;

-- =====================================================================
-- 0. Pre-flight
-- =====================================================================
do $pre$
begin
  if to_regprocedure('public._profile_visible(uuid)') is null then
    raise exception 'UPDATE 0015 STOPPED — nothing was changed. Apply 0014_privacy_notifications_working_days.sql first.';
  end if;
  if to_regclass('public.update_0015_backup') is not null then
    raise exception 'UPDATE 0015 STOPPED — nothing was changed. 0015 has already been applied to this database.';
  end if;
end $pre$;

-- Remember which roles held table-wide UPDATE, so the rollback restores
-- exactly that on any install path. Not readable by app users.
create table public.update_0015_backup (role_name text primary key);
revoke all on public.update_0015_backup from public, anon, authenticated;
alter table public.update_0015_backup enable row level security;
insert into public.update_0015_backup(role_name)
select r from unnest(array['anon', 'authenticated']) r
 where exists (select 1 from pg_roles where rolname = r)
   and has_table_privilege(r, 'public.projects', 'UPDATE');

-- =====================================================================
-- 1. Column-level UPDATE on projects
-- =====================================================================
revoke update on public.projects from anon, authenticated;
grant update (name, description, start_date, deadline, planned_hours, prior_hours, status)
  on public.projects to authenticated;

comment on policy projects_update on public.projects is
  'Only the owning Project Manager may update a project (update 0009). Update 0015: only name, description, dates, planned/earlier hours and status are updatable by app users.';

insert into public.audit_logs(actor_name, action, detail)
values ('Database operator', 'Update 0015 applied',
        'Project managers can edit their projects'' details; the project code, owner and creation date can no longer be changed by app users.');

do $sum$
begin
  raise notice 'UPDATE 0015 applied: owning project managers edit name, description, dates and hours; code, id, pm_id and created_at are fixed for app users.';
end $sum$;

commit;

notify pgrst, 'reload schema';
