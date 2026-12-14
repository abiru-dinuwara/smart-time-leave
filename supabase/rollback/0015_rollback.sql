-- =====================================================================
-- Rollback for 0015 — restores the 0014 privileges on public.projects exactly.
-- STOPS, changing nothing, if 0015 is not applied.
-- The app's "Edit details" form keeps working after a rollback (it only
-- changes columns that were always updatable).
-- =====================================================================
begin;
do $pre$
begin
  if to_regclass('public.update_0015_backup') is null then
    raise exception '0015 ROLLBACK STOPPED — nothing was changed. 0015 is not applied.';
  end if;
end $pre$;

revoke update (name, description, start_date, deadline, planned_hours, prior_hours, status)
  on public.projects from authenticated;
do $restore$
declare b record;
begin
  for b in select role_name from public.update_0015_backup loop
    execute format('grant update on public.projects to %I', b.role_name);
  end loop;
end $restore$;
comment on policy projects_update on public.projects is null;
drop table public.update_0015_backup;

insert into public.audit_logs(actor_name, action, detail)
values ('Database operator', 'Update 0015 rolled back', 'Restored the 0014 update privileges on projects.');
commit;
notify pgrst, 'reload schema';
