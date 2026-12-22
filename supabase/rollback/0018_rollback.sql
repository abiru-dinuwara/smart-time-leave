-- =====================================================================
-- Rollback for 0018 — restores the 0014 behaviour.
-- STOPS, changing nothing, if 0018 is not applied.
--
-- Milestone DATA IS KEPT. The table is renamed to project_milestones_0018_saved and
-- locked (row level security on, no policy, no app privileges), so nobody but a
-- database operator can see it. Applying 0018 again renames it back.
-- To remove the saved milestones for good, drop that table yourself after checking
-- it (drop table public.project_milestones_0018_saved;) — this script never does.
--
-- Deploy the previous app build FIRST (or at the same time): the 0018 app build
-- calls leave_assist_calendar() and reads project_milestones, so without them the
-- leave assistant shows "needs a database update" and the project page cannot
-- list milestones. The manual leave form and every other screen keep working.
-- =====================================================================
begin;
do $pre$
begin
  if to_regprocedure('public.leave_assist_calendar(integer)') is null then
    raise exception '0018 ROLLBACK STOPPED — nothing was changed. 0018 is not applied.';
  end if;
end $pre$;

drop trigger if exists project_milestones_validate on public.project_milestones;
drop trigger if exists project_milestones_audit on public.project_milestones;
drop policy if exists pms_read on public.project_milestones;
drop policy if exists pms_insert on public.project_milestones;
drop policy if exists pms_update on public.project_milestones;
drop policy if exists pms_delete on public.project_milestones;
revoke all on public.project_milestones from anon, authenticated;
alter table public.project_milestones rename to project_milestones_0018_saved;

drop function public.project_milestones_before_write();
drop function public.project_milestones_audit();
drop function public.can_edit_project_plan(uuid);
drop function public.leave_assist_calendar(integer);

insert into public.audit_logs(actor_name, action, detail)
values ('Database operator', 'Update 0018 rolled back',
        'Leave assistant calendar removed. Project milestones were kept in project_milestones_0018_saved.');
commit;
notify pgrst, 'reload schema';
