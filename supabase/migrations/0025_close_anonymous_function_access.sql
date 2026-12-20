-- =====================================================================
-- UPDATE 0025 — CLOSE ANONYMOUS ACCESS TO DATABASE FUNCTIONS (security fix, QA finding H1)
-- Run this file ON ITS OWN, after 0023. It changes privileges and one function guard only:
-- no table, column, row or application behaviour changes for signed-in users.
--
-- THE PROBLEM
--   PostgreSQL gives EVERY new function an EXECUTE grant to PUBLIC (everyone, including the
--   not-signed-in "anon" role of the Supabase web API). 0002 tried to switch that off with
--   "alter default privileges IN SCHEMA public revoke ..." but a per-schema default privilege
--   cannot remove the global PUBLIC grant. 0010 noticed this and revoked it for five functions
--   by hand; every other function created since kept it. On a database with 0001-0023 applied,
--   19 non-trigger functions (and 10 trigger functions) were callable by anyone holding the
--   public publishable key:
--
--       POST /rest/v1/rpc/approval_routing_issues      (no login)
--
--   approval_routing_issues() skipped its own permission check when auth.uid() was null, so it
--   returned every active employee's name, role and profile id plus the id and dates of every
--   pending leave, timesheet and cancellation request. The other 18 functions refuse a caller
--   with no login, so they leaked nothing, but they must not be reachable at all.
--
-- WHAT THIS UPDATE DOES
--   1. Revokes EXECUTE from PUBLIC and anon on EVERY function this project owns in schema
--      public (extension functions are left alone). Signed-in users and service_role keep exactly
--      the access they have today: each function a signed-in user can run already has its own
--      explicit grant to authenticated (checked: none relied on PUBLIC); where service_role relied
--      on PUBLIC alone (small helpers such as org_today()), it gets an explicit grant.
--   2. Grants anon EXECUTE on one function only: calendar_feed(text), the secret-token
--      calendar link served by /feeds/[token]. It returns nothing without a valid token.
--   3. Switches OFF the global PUBLIC default for functions created from now on (the form
--      WITHOUT "in schema", which is the one that works). A future function is private until a
--      migration GRANTs it - which is what 0002 always intended.
--   4. approval_routing_issues(): a missing sign-in is now refused like any other caller. Only a
--      trusted database session (the SQL editor / migrations, session user postgres or
--      supabase_admin) may call it without a sign-in, as the verify scripts do.
--   5. Stops, rolling everything back, if any function is still open to PUBLIC or anon afterwards.
--
-- SAFE TO RE-RUN: every statement is idempotent. There is no rollback script on purpose, because
-- reversing this update would re-open the leak. If a signed-in role ever loses access to a
-- function it needs, fix it with one targeted statement, for example:
--     grant execute on function public.my_function(args) to authenticated;
-- =====================================================================
begin;

do $pre$
begin
  if to_regprocedure('public.approval_routing_issues()') is null
     or to_regprocedure('public.calendar_feed(text)') is null
     or to_regclass('public.project_allocations') is null then
    raise exception 'UPDATE 0025 STOPPED — nothing was changed. Apply 0023 and the earlier updates first.';
  end if;
end $pre$;

-- ---------------------------------------------------------------------
-- 1. Close the functions we own. (A function owned by another role, such as an extension's, is
--    not ours to change and is skipped.) Signed-in users and the server-side service role keep
--    exactly the access they have today: where one of them could run a function only THROUGH the
--    PUBLIC grant being removed, it gets its own explicit grant. (On a normal install that adds
--    nothing for signed-in users; it keeps the service role's access to small helpers such as
--    org_today(). Trigger functions are never re-granted: a trigger needs no EXECUTE to fire.)
-- ---------------------------------------------------------------------
do $sweep$
declare
  f record;
  keep text[];
  r text;
  had boolean;
begin
  for f in
    select p.oid, p.oid::regprocedure as sig, (p.prorettype = 'trigger'::regtype) as is_trigger
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prokind in ('f', 'p')
      and p.proowner = (select oid from pg_roles where rolname = current_user)
      and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')
  loop
    keep := '{}';
    foreach r in array array['authenticated', 'service_role'] loop
      if not f.is_trigger and exists (select 1 from pg_roles where rolname = r) and has_function_privilege(r, f.oid, 'execute') then
        keep := keep || r;
      end if;
    end loop;
    execute format('revoke execute on routine %s from public, anon', f.sig);
    foreach r in array keep loop
      if not has_function_privilege(r, f.oid, 'execute') then
        execute format('grant execute on routine %s to %I', f.sig, r);
      end if;
    end loop;
  end loop;
end $sweep$;

-- ---------------------------------------------------------------------
-- 2. The only anonymous entry point: the calendar feed (needs a secret token to return anything).
-- ---------------------------------------------------------------------
grant execute on function public.calendar_feed(text) to anon;

-- ---------------------------------------------------------------------
-- 3. Functions created after this point are private until deliberately granted.
--    NOTE: no "in schema" - only the global form removes PostgreSQL's built-in PUBLIC grant.
-- ---------------------------------------------------------------------
alter default privileges revoke execute on functions from public;
alter default privileges in schema public revoke execute on functions from anon;

-- ---------------------------------------------------------------------
-- 4. approval_routing_issues(): refuse a missing sign-in. (Body unchanged from 0010 apart from
--    the guard; the function keeps its existing grants.)
-- ---------------------------------------------------------------------
create or replace function public.approval_routing_issues()
returns table (issue text, profile_id uuid, full_name text, role public.app_role,
               request_kind text, request_id uuid, detail text)
language plpgsql stable security definer set search_path = '' as $$
begin
  -- Signed-in System Administrator / HR / CHRO only. With no sign-in the only exception is a
  -- trusted database session (SQL editor, migrations), never the web API.
  if not public.is_role('admin', 'hr', 'chro')
     and not (auth.uid() is null and session_user in ('postgres', 'supabase_admin')) then
    raise exception 'Not allowed.';
  end if;
  return query
  select 'no_approver'::text, p.id, p.full_name, p.role, null::text, null::uuid,
         case when p.manager_id is null then format('No %s assigned.', public._role_label(public._required_approver_role(p.role)))
              when a.id is null then 'The assigned approver no longer exists.'
              when not a.active then format('Assigned approver %s is inactive.', a.full_name)
              else format('Assigned approver %s is a %s; a %s must be assigned to a %s.', a.full_name, public._role_label(a.role),
                          public._role_label(p.role), public._role_label(public._required_approver_role(p.role))) end
  from public.profiles p
  left join public.profiles a on a.id = p.manager_id
  where p.active and public._required_approver_role(p.role) is not null and public._assigned_approver(p.id) is null
  union all
  select 'pending_without_approver', x.user_id, p.full_name, p.role, x.k, x.id,
         case when public._required_approver_role(p.role) is null
              then format('%s %s from before this person became %s: needs operator review.', x.k, x.d, public._role_label(p.role))
              else format('%s %s is waiting but nobody is authorised to decide it.', x.k, x.d) end
  from (select 'Leave request'::text as k, l.id, l.user_id, format('(%s to %s)', l.start_date, l.end_date) as d
          from public.leave_requests l where l.status = 'pending'
        union all
        select 'Timesheet', s.id, s.user_id, format('(%s)', s.work_date) from public.daily_timesheets s where s.status = 'submitted'
        union all
        select 'Leave cancellation', c.id, c.requested_by, '' from public.leave_cancellation_requests c where c.status = 'pending') x
  join public.profiles p on p.id = x.user_id
  where public._assigned_approver(x.user_id) is null
  order by 1, 3;
end $$;

-- ---------------------------------------------------------------------
-- 5. Prove it, or change nothing.
-- ---------------------------------------------------------------------
do $post$
declare
  open_fns text;
begin
  select string_agg(p.oid::regprocedure::text, ', ' order by p.proname) into open_fns
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
    and p.prokind in ('f', 'p')
    and p.proowner = (select oid from pg_roles where rolname = current_user)
    and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')
    and p.oid <> 'public.calendar_feed(text)'::regprocedure
    and (has_function_privilege('anon', p.oid, 'execute')
         or exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a where a.grantee = 0));
  if open_fns is not null then
    raise exception 'UPDATE 0025 STOPPED — nothing was changed. These functions are still open to the public: %', open_fns;
  end if;
end $post$;

commit;
