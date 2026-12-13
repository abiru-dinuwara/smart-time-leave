-- =====================================================================
-- Rollback for 0014 — restores the 0013 behaviour exactly.
-- STOPS, changing nothing, if 0014 is not applied.
-- =====================================================================
begin;
do $pre$
begin
  if to_regprocedure('public._profile_visible(uuid)') is null then
    raise exception '0014 ROLLBACK STOPPED — nothing was changed. 0014 is not applied.';
  end if;
end $pre$;

drop policy profiles_read on public.profiles;
create policy profiles_read on public.profiles for select to authenticated
  using (public.is_member() or id = auth.uid());
drop function public._profile_visible(uuid);

grant update on public.notifications to authenticated;

-- the definitions 0014 replaced, exactly as they were on this database
do $restore$
declare b record;
begin
  for b in select name, def from public.update_0014_backup loop
    if b.def is null then
      execute format('drop function if exists %s', b.name);
    else
      execute b.def;
    end if;
  end loop;
end $restore$;
drop table public.update_0014_backup;

insert into public.audit_logs(actor_name, action, detail)
values ('Database operator', 'Update 0014 rolled back', 'Restored the 0013 profile, notification and working-day behaviour.');
commit;
notify pgrst, 'reload schema';
