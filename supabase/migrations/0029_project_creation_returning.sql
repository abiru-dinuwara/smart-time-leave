-- Fix the INSERT ... RETURNING regression introduced by update 0028.
-- Apply after 0028. No data changes, no broader role grants.
begin;
do $$ begin
  if to_regprocedure('public.executive_project_catalog()') is null then
    raise exception 'Apply migration 0028 before 0029.';
  end if;
end $$;

-- A STABLE lookup by project ID cannot see the row being inserted in the
-- current statement. Check the ownership columns directly on that row.
-- Require the current PM role as well, so a former PM cannot use stale ownership.
drop policy if exists projects_read on public.projects;
create policy projects_read on public.projects for select to authenticated
  using (public.is_member() and (
    (public.is_role('pm') and pm_id = auth.uid())
    or public.can_read_project(id)
  ));
commit;
notify pgrst, 'reload schema';
