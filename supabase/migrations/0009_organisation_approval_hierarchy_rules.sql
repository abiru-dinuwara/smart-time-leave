-- =====================================================================
-- 0009 — Seven-role organisation hierarchy, STAGE 2 of 2 (rules + data)
--
-- PREREQUISITES
--   * 0001 … 0008 applied (0008 adds the role values used here).
--   * PRODUCTION: an operator-reviewed account mapping has been written to
--     public.role_migration_plan for every ACTIVE Leadership / Admin account
--     (see docs/UPDATE-0008.md § Required manual account mapping). This file
--     STOPS, changing nothing, while any active legacy account is unmapped.
--
-- One transaction: it either all applies or nothing changes.
-- Never edits 0001–0008. Every function below is rebuilt from its LATEST
-- definition (0005 / 0006 / 0007) so no later improvement is lost.
--
-- THE SEVEN ACTIVE ROLES
--   employee  Employee              leader  Team Leader
--   pm        Project Manager       manager Manager
--   hr        Human Resources (HR)  chro    Chief Human Resources Officer
--   ceo       Chief Executive Officer
--   'leadership' and 'admin' are RETIRED: still physically in the enum for
--   historical records, but forbidden on every profile and powerless.
--
-- WHO APPROVES WHAT (leave, daily timesheets, leave cancellations, conflicts)
--   Employee / Team Leader / Project Manager -> their assigned active Manager
--   Manager / HR                             -> their assigned active CHRO
--   CHRO                                     -> their assigned active CEO
--   CEO                                      -> no personal requests at all
--   profiles.manager_id holds the assigned approver. It counts ONLY when the
--   approver is active and has exactly the required role. No fallbacks, no
--   HR route, no administrator override, no auto-approval, no delegation.
-- =====================================================================

begin;

-- =====================================================================
-- 0. Pre-flight
-- =====================================================================
do $pre$
declare
  missing text;
begin
  if not exists (
    select 1 from pg_enum e
    join pg_type t on t.oid = e.enumtypid
    join pg_namespace n on n.oid = t.typnamespace
    where n.nspname = 'public' and t.typname = 'app_role' and e.enumlabel = 'ceo') then
    raise exception 'Run 0008_organisation_approval_hierarchy.sql first: it adds the new role values.';
  end if;
  if to_regclass('public.role_migration_plan') is null then
    raise exception 'Run 0008_organisation_approval_hierarchy.sql first: public.role_migration_plan is missing.';
  end if;

  select string_agg(format('%s <%s> (%s)', p.full_name, p.email, p.role), '; ' order by p.full_name)
    into missing
  from public.profiles p
  where p.role in ('leadership', 'admin') and p.active
    and not exists (select 1 from public.role_migration_plan m where m.profile_id = p.id and m.applied_at is null);
  if missing is not null then
    raise exception 'UPDATE 0008 STOPPED — nothing was changed. These active accounts still have a retired role and no operator-reviewed mapping: %. Add a row for each to public.role_migration_plan (see docs/UPDATE-0008.md), then run this migration again.', missing;
  end if;
end $pre$;

-- =====================================================================
-- 1. Role helpers (pure)
-- =====================================================================
create or replace function public._required_approver_role(p_role public.app_role) returns public.app_role
language sql immutable set search_path = '' as $$
  select case
           when p_role in ('employee', 'leader', 'pm') then 'manager'
           when p_role in ('manager', 'hr')            then 'chro'
           when p_role = 'chro'                        then 'ceo'
           else null
         end::public.app_role
$$;

create or replace function public._role_label(p_role public.app_role) returns text
language sql immutable set search_path = '' as $$
  select case p_role
           when 'employee'   then 'Employee'
           when 'leader'     then 'Team Leader'
           when 'pm'         then 'Project Manager'
           when 'manager'    then 'Manager'
           when 'hr'         then 'HR'
           when 'chro'       then 'CHRO'
           when 'ceo'        then 'CEO'
           when 'leadership' then 'Leadership (retired role)'
           when 'admin'      then 'Administrator (retired role)'
           else 'Unknown'
         end
$$;

create or replace function public._route_label(p_route text) returns text
language sql immutable set search_path = '' as $$
  select case p_route when 'manager' then 'Manager' when 'chro' then 'CHRO' when 'ceo' then 'CEO'
                      when 'hr' then 'HR (before update 0008)' else 'no approver' end
$$;

-- Transaction-local switch used only by trusted routing code below, so the
-- leave trigger lets a pending request's route follow a reassignment.
create or replace function public._routing_internal() returns boolean
language sql stable set search_path = '' as $$
  select coalesce(current_setting('app.routing_internal', true), '') = 'on'
$$;

-- =====================================================================
-- 2. Apply the operator-reviewed account mapping
-- =====================================================================
insert into public.audit_logs(actor_name, action, detail)
select 'Update 0008 migration', 'Role mapping applied',
       format('%s <%s>: %s -> %s; approver %s; reviewed by %s%s',
              p.full_name, p.email, p.role, m.new_role, coalesce(a.full_name, 'none'), m.reviewed_by,
              case when m.note <> '' then ' — ' || m.note else '' end)
from public.role_migration_plan m
join public.profiles p on p.id = m.profile_id
left join public.profiles a on a.id = m.new_manager_id
where m.applied_at is null;

update public.profiles p
   set role = m.new_role::public.app_role, manager_id = m.new_manager_id
  from public.role_migration_plan m
 where m.profile_id = p.id and m.applied_at is null;

update public.role_migration_plan set applied_at = now() where applied_at is null;

-- Inactive legacy accounts that were not mapped: Employee, still inactive (no access).
insert into public.audit_logs(actor_name, action, detail)
select 'Update 0008 migration', 'Retired role removed',
       format('%s <%s>: inactive %s account set to employee (remains inactive)', full_name, email, role)
from public.profiles where role in ('leadership', 'admin') and not active;
update public.profiles set role = 'employee' where role in ('leadership', 'admin') and not active;

-- The CEO never tracks time and has no approver.
update public.profiles set tracks_time = false where role = 'ceo' and tracks_time;
update public.profiles set manager_id = null where role = 'ceo' and manager_id is not null;

-- Every approver named in the reviewed mapping must be valid.
do $chk$
declare bad text;
begin
  select string_agg(format('%s (%s) -> %s (%s%s)', p.full_name, p.role, a.full_name, a.role,
                           case when a.active then '' else ', inactive' end), '; ')
    into bad
  from public.role_migration_plan m
  join public.profiles p on p.id = m.profile_id
  join public.profiles a on a.id = m.new_manager_id
  where a.role is distinct from public._required_approver_role(p.role) or not a.active;
  if bad is not null then
    raise exception 'UPDATE 0008 STOPPED — nothing was changed. These reviewed mappings name an approver with the wrong role or an inactive approver: %. Employees, Team Leaders and Project Managers report to a Manager; Managers and HR to a CHRO; a CHRO to a CEO.', bad;
  end if;
end $chk$;

-- Retired roles can never be assigned again; CEO rules are data constraints.
alter table public.profiles drop constraint if exists profiles_retired_roles_chk;
alter table public.profiles add constraint profiles_retired_roles_chk check (role not in ('leadership', 'admin'));
alter table public.profiles drop constraint if exists profiles_ceo_no_time_chk;
alter table public.profiles add constraint profiles_ceo_no_time_chk check (role <> 'ceo' or not tracks_time);
alter table public.profiles drop constraint if exists profiles_ceo_no_approver_chk;
alter table public.profiles add constraint profiles_ceo_no_approver_chk check (role <> 'ceo' or manager_id is null);

-- =====================================================================
-- 3. Identity and the single source of truth for approval authority
-- =====================================================================
-- Retired roles are never members, even if a row somehow carried one.
create or replace function public.me_role() returns public.app_role
language sql stable security definer set search_path = '' as $$
  select role from public.profiles
  where id = auth.uid() and active and role not in ('leadership', 'admin')
$$;

create or replace function public.is_member() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.profiles
                 where id = auth.uid() and active and role not in ('leadership', 'admin'))
$$;

create or replace function public.is_role(variadic roles public.app_role[]) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(public.me_role() = any (roles), false)
$$;

-- Does this person have personal timesheet / leave features? (everyone but the CEO)
create or replace function public._has_personal_workflow(p_user uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select p.role not in ('ceo', 'leadership', 'admin') from public.profiles p where p.id = p_user), false)
$$;

-- THE assigned approver of p_emp: manager_id, only if that person is active,
-- is not p_emp, and has exactly the role the hierarchy requires. Otherwise NULL.
create or replace function public._assigned_approver(p_emp uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select a.id
  from public.profiles e
  join public.profiles a on a.id = e.manager_id
  where e.id = p_emp
    and a.active and a.id <> e.id
    and a.role not in ('leadership', 'admin')
    and a.role = public._required_approver_role(e.role)
$$;

-- The route (= the approver's role) for p_emp's requests: 'manager' | 'chro' | 'ceo' | NULL (CEO).
create or replace function public._approval_route(p_emp uuid) returns text
language sql stable security definer set search_path = '' as $$
  select public._required_approver_role(p.role)::text from public.profiles p where p.id = p_emp
$$;

-- "Is the logged-in user p_emp's assigned approver?" Used for read access. A
-- stale or wrong-role manager_id grants nothing.
create or replace function public.manages(p_emp uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(public.is_member() and public._assigned_approver(p_emp) = auth.uid(), false)
$$;

-- Kept for compatibility with 0003/0004 callers; same meaning as _assigned_approver.
create or replace function public._leave_manager(p_emp uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select public._assigned_approver(p_emp)
$$;

-- Who receives a request on route p_route: the single assigned approver, and
-- only if p_route is the requester's CURRENT route (a forged or retired route
-- such as 'hr' reaches nobody).
create or replace function public._route_approvers(p_emp uuid, p_route text) returns setof uuid
language sql stable security definer set search_path = '' as $$
  select a from (select public._assigned_approver(p_emp) as a) x
  where a is not null and p_route is not null and p_route = public._approval_route(p_emp)
$$;

create or replace function public._leave_approvers(p_emp uuid) returns setof uuid
language sql stable security definer set search_path = '' as $$
  select public._route_approvers(p_emp, public._approval_route(p_emp))
$$;

-- Refuse a submission that nobody is authorised to decide, with a precise reason.
create or replace function public._require_approver(p_emp uuid, p_route text) returns void
language plpgsql stable security definer set search_path = '' as $$
declare
  e   public.profiles;
  a   public.profiles;
  req public.app_role;
begin
  select * into e from public.profiles where id = p_emp;
  req := public._required_approver_role(e.role);
  if req is null then
    raise exception 'The % role has no approval route, so personal timesheets and leave cannot be submitted.', public._role_label(e.role);
  end if;
  if p_route is distinct from req::text then
    raise exception 'Invalid approval route.';
  end if;
  if public._assigned_approver(p_emp) is not null then return; end if;
  if e.manager_id is null then
    raise exception 'You do not have an assigned % approver, so this request cannot be sent. Ask HR, the CHRO or the CEO to assign one on the People page.', public._role_label(req);
  end if;
  select * into a from public.profiles where id = e.manager_id;
  if not a.active then
    raise exception 'Your assigned approver (%) is inactive, so this request cannot be sent. Ask HR, the CHRO or the CEO to assign an active %.', a.full_name, public._role_label(req);
  end if;
  raise exception 'Your assigned approver (%) is a %, but your requests must go to a %. Ask HR, the CHRO or the CEO to correct your approver on the People page.',
    a.full_name, public._role_label(a.role), public._role_label(req);
end $$;

-- May the logged-in user decide a request from p_emp on route p_route right now?
-- ONE rule for leave, timesheets, cancellations, conflicts, queues and counts.
create or replace function public.can_decide_request(p_emp uuid, p_route text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(
    public.is_member()
    and p_emp <> auth.uid()
    and p_route is not null
    and p_route = public._approval_route(p_emp)
    and public._assigned_approver(p_emp) = auth.uid(),
    false)
$$;

create or replace function public.can_decide_leave(p_emp uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select public.can_decide_request(p_emp, public._approval_route(p_emp))
$$;

-- Notifications go to the single assigned approver only (never to all HR / all Managers).
create or replace function public._notify_route(p_emp uuid, p_route text, p_type text, p_text text, p_link text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.notifications(user_id, type, text, link)
  select a, p_type, p_text, p_link from public._route_approvers(p_emp, p_route) a;
end $$;

create or replace function public._notify_approvers(p_emp uuid, p_type text, p_text text, p_link text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public._notify_route(p_emp, public._approval_route(p_emp), p_type, p_text, p_link);
end $$;

create or replace function public._notify_leave_manager(p_emp uuid, p_type text, p_text text, p_link text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public._notify_route(p_emp, public._approval_route(p_emp), p_type, p_text, p_link);
end $$;

-- Message for a refused decision, per route.
create or replace function public._decide_refusal(p_emp uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case public._approval_route(p_emp)
           when 'manager' then 'Only the requester''s assigned Manager can decide this request.'
           when 'chro'    then 'Requests from Managers and HR are decided only by their assigned CHRO.'
           when 'ceo'     then 'Requests from the CHRO are decided only by their assigned CEO.'
           else 'This request has no approval route. Ask HR, the CHRO or the CEO to review it.'
         end
$$;

-- =====================================================================
-- 4. Profile rules: who may change what, and reporting-line validation
-- =====================================================================
create or replace function public.guard_profile_update() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  r  public.app_role := public.me_role();
begin
  if me is null then return new; end if;   -- trusted operator (SQL editor / service role)
  if new.id <> old.id or new.email <> old.email then
    raise exception 'This field cannot be changed.';
  end if;
  if r is null then raise exception 'Not allowed.'; end if;

  -- Your own profile: name only. Nobody raises their own authority.
  if old.id = me then
    if (new.role, new.manager_id, new.emp_no, new.department, new.team, new.position, new.tracks_time, new.active)
       is distinct from
       (old.role, old.manager_id, old.emp_no, old.department, old.team, old.position, old.tracks_time, old.active) then
      raise exception 'You can only change your name. Your role, approver and account settings are managed by HR, the CHRO or the CEO.';
    end if;
    return new;
  end if;

  -- Application roles: the CEO only, and never to or from CEO.
  if new.role is distinct from old.role then
    if r <> 'ceo' then
      raise exception 'Only the CEO can change application roles.';
    end if;
    if new.role = 'ceo' or old.role = 'ceo' then
      raise exception 'CEO access can only be granted or removed by a trusted database operator.';
    end if;
  end if;

  if r = 'ceo' then
    if old.role = 'ceo' and (new.manager_id, new.tracks_time, new.active) is distinct from (old.manager_id, old.tracks_time, old.active) then
      raise exception 'CEO accounts are managed by a trusted database operator.';
    end if;
    return new;
  elsif r = 'chro' then
    if old.role = 'ceo' then
      raise exception 'CEO accounts are managed by a trusted database operator.';
    end if;
    return new;
  elsif r = 'hr' then
    if old.role in ('chro', 'ceo') then
      raise exception 'HR cannot change CHRO or CEO accounts.';
    end if;
    return new;
  end if;
  raise exception 'Only HR, the CHRO or the CEO can change other people''s profiles.';
end $$;

-- Reporting-line validation, for EVERYONE (app users and operators alike).
create or replace function public.profiles_validate_hierarchy() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  req   public.app_role;
  a     public.profiles;
  cur   uuid;
  depth int := 0;
begin
  if new.role in ('leadership', 'admin') then
    raise exception 'The % role has been retired. Choose one of: Employee, Team Leader, Project Manager, Manager, HR, CHRO, CEO.', new.role;
  end if;
  if new.role = 'ceo' then new.tracks_time := false; end if;

  -- keep at least one active CEO once one exists
  if tg_op = 'UPDATE' and old.role = 'ceo' and old.active and (new.role <> 'ceo' or not new.active)
     and not exists (select 1 from public.profiles where role = 'ceo' and active and id <> old.id) then
    raise exception 'At least one active CEO must remain. Provision the new CEO first.';
  end if;

  if tg_op = 'UPDATE' and new.role is not distinct from old.role and new.manager_id is not distinct from old.manager_id then
    return new;
  end if;

  req := public._required_approver_role(new.role);
  if new.manager_id is not null then
    select * into a from public.profiles where id = new.manager_id;
    if not (found and a.active and a.id <> new.id and req is not null and a.role = req) then
      if tg_op = 'UPDATE' and new.manager_id is not distinct from old.manager_id then
        -- the role changed and the old approver no longer fits: clear it (shown as a warning)
        new.manager_id := null;
      elsif new.manager_id = new.id then
        raise exception 'Nobody can be their own approver.';
      elsif req is null then
        raise exception 'The CEO has no approver.';
      elsif not found then
        raise exception 'The selected approver does not exist.';
      elsif not a.active then
        raise exception 'The selected approver (%) is inactive. Choose an active %.', a.full_name, public._role_label(req);
      else
        raise exception 'A % must be assigned to an active %. % is a %.',
          public._role_label(new.role), public._role_label(req), a.full_name, public._role_label(a.role);
      end if;
    end if;
  end if;

  -- no circular reporting lines
  cur := new.manager_id;
  while cur is not null loop
    if cur = new.id then raise exception 'This would create a circular reporting relationship.'; end if;
    depth := depth + 1;
    if depth > 50 then raise exception 'This would create a circular reporting relationship.'; end if;
    select manager_id into cur from public.profiles where id = cur;
  end loop;
  return new;
end $$;

-- profiles_guard fires first (alphabetical), then this one.
drop trigger if exists profiles_hierarchy on public.profiles;
create trigger profiles_hierarchy before insert or update on public.profiles
  for each row execute function public.profiles_validate_hierarchy();

-- Re-route a person's pending requests after a role / approver change. The
-- former approver loses authority at once (authority is computed live); the
-- new approver is notified; anything left without an approver is audited.
create or replace function public._reconcile_pending(p_emp uuid, p_notify boolean default true) returns int
language plpgsql security definer set search_path = '' as $$
declare
  route text := public._approval_route(p_emp);
  appr  uuid := public._assigned_approver(p_emp);
  who   text;
  n     int := 0;
  k     int;
  total int;
begin
  perform set_config('app.routing_internal', 'on', true);
  update public.leave_requests set approval_route = route
   where user_id = p_emp and status = 'pending' and approval_route is distinct from route;
  get diagnostics k = row_count; n := n + k;
  update public.daily_timesheets set approval_route = route, updated_at = now()
   where user_id = p_emp and status = 'submitted' and approval_route is distinct from route;
  get diagnostics k = row_count; n := n + k;
  update public.leave_cancellation_requests set approval_route = route, updated_at = now()
   where requested_by = p_emp and status = 'pending' and approval_route is distinct from route;
  get diagnostics k = row_count; n := n + k;
  perform set_config('app.routing_internal', 'off', true);

  select (select count(*) from public.leave_requests where user_id = p_emp and status = 'pending')
       + (select count(*) from public.daily_timesheets where user_id = p_emp and status = 'submitted')
       + (select count(*) from public.leave_cancellation_requests where requested_by = p_emp and status = 'pending')
    into total;
  if total = 0 then return 0; end if;

  select full_name into who from public.profiles where id = p_emp;
  if appr is null then
    perform public._audit('Pending requests need an approver',
      format('%s has %s pending request(s) and no valid assigned %s', who, total, public._route_label(route)));
  else
    if p_notify then
      perform public._notify(appr, 'approval',
        format('%s pending request(s) from %s now await your approval.', total, who), '/approvals');
    end if;
    perform public._audit('Pending requests re-routed',
      format('%s — %s pending request(s) now with %s (%s)', who, total,
             (select full_name from public.profiles where id = appr), public._route_label(route)));
  end if;
  return total;
end $$;

create or replace function public.profiles_after_hierarchy_change() returns trigger
language plpgsql security definer set search_path = '' as $$
declare rep record;
begin
  if (new.role, new.manager_id, new.active) is not distinct from (old.role, old.manager_id, old.active) then
    return null;
  end if;
  if (new.role, new.manager_id) is distinct from (old.role, old.manager_id) then
    -- tell the approver only when the request really moved to someone new
    perform public._reconcile_pending(new.id,
      new.manager_id is distinct from old.manager_id
      or public._required_approver_role(new.role) is distinct from public._required_approver_role(old.role));
  end if;
  -- this person's role / active state decides whether they can approve their reports
  if (new.role, new.active) is distinct from (old.role, old.active) then
    for rep in select id from public.profiles where manager_id = new.id and id <> new.id loop
      perform public._reconcile_pending(rep.id, true);
    end loop;
  end if;
  return null;
end $$;

drop trigger if exists profiles_reconcile on public.profiles;
create trigger profiles_reconcile after update on public.profiles
  for each row execute function public.profiles_after_hierarchy_change();

-- New sign-ups are ordinary Employees. Nobody becomes an executive by signing up first.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
declare dom text;
begin
  select allowed_email_domain into dom from public.org_settings;
  if dom is not null and dom <> '' and lower(split_part(new.email, '@', 2)) <> lower(dom) then
    raise exception 'Sign-ups are limited to @% email addresses.', dom;
  end if;
  insert into public.profiles(id, email, full_name, role)
  values (new.id, new.email,
          coalesce(nullif(new.raw_user_meta_data ->> 'full_name', ''), split_part(new.email, '@', 1)),
          'employee');
  return new;
end $$;

-- Trusted provisioning (SQL editor / service role only): set a role and approver
-- with full validation. The only way to create or change a CEO account.
create or replace function public.operator_set_role(p_profile uuid, p_role public.app_role, p_approver uuid default null, p_note text default '')
returns void
language plpgsql security definer set search_path = '' as $$
declare who text;
begin
  if auth.uid() is not null then
    raise exception 'operator_set_role is for a trusted database operator only (SQL editor or service role).';
  end if;
  update public.profiles set role = p_role, manager_id = p_approver where id = p_profile returning full_name into who;
  if not found then raise exception 'Profile not found.'; end if;
  insert into public.audit_logs(actor_name, action, detail)
  values ('Database operator', 'Role provisioned',
          format('%s -> %s, approver %s%s', who, public._role_label(p_role),
                 coalesce((select full_name from public.profiles where id = p_approver), 'none'),
                 case when coalesce(btrim(p_note), '') <> '' then ' — ' || btrim(p_note) else '' end));
end $$;

-- =====================================================================
-- 5. CEO: no personal timesheet or leave (database-level)
-- =====================================================================
create or replace function public.time_entry_personal_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if public._ts_internal() then return new; end if;
  if not public._has_personal_workflow(new.user_id) and (tg_op = 'INSERT' or auth.uid() is not null) then
    raise exception 'The CEO does not have a personal timesheet. Time entries cannot be created or edited for this account.';
  end if;
  return new;
end $$;
drop trigger if exists time_entries_00_personal_guard on public.time_entries;
create trigger time_entries_00_personal_guard before insert or update on public.time_entries
  for each row execute function public.time_entry_personal_guard();

create or replace function public.daily_timesheet_personal_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not public._has_personal_workflow(new.user_id) then
    raise exception 'The CEO does not have a personal timesheet.';
  end if;
  return new;
end $$;
drop trigger if exists daily_timesheets_00_personal_guard on public.daily_timesheets;
create trigger daily_timesheets_00_personal_guard before insert on public.daily_timesheets
  for each row execute function public.daily_timesheet_personal_guard();

create or replace function public.leave_personal_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if public._has_personal_workflow(new.user_id) then return new; end if;
  if tg_op = 'INSERT' then
    raise exception 'The CEO does not have personal leave. Leave requests cannot be created for this account.';
  end if;
  -- Records from before someone became CEO are kept intact. The account may only
  -- withdraw them (cancel), never edit or resubmit.
  if auth.uid() is not null and not public._routing_internal() and old.user_id = auth.uid() and new.status <> 'cancelled' then
    raise exception 'The CEO does not have personal leave. This request can only be cancelled.';
  end if;
  return new;
end $$;
drop trigger if exists leave_00_personal_guard on public.leave_requests;
create trigger leave_00_personal_guard before insert or update on public.leave_requests
  for each row execute function public.leave_personal_guard();

-- =====================================================================
-- 6. Leave workflow (latest 0006 / 0005 definitions + new hierarchy)
-- =====================================================================
create or replace function public.leave_before_write() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  wd int;
  needs_check boolean;
  submitting boolean;
  today date := public.org_today();
begin
  new.updated_at := now();
  submitting := new.status = 'pending' and (tg_op = 'INSERT' or old.status is distinct from 'pending');

  if auth.uid() is not null then
    if new.end_date < new.start_date then
      raise exception 'The Last Day cannot be earlier than the First Day.';
    end if;
    if (tg_op = 'INSERT' or submitting
        or (old.start_date, old.end_date) is distinct from (new.start_date, new.end_date))
       and new.status in ('draft', 'pending')
       and new.start_date < today then
      raise exception 'Leave cannot start in the past. The earliest First Day is today (%).', today;
    end if;
    if submitting and coalesce(btrim(new.reason), '') = '' then
      raise exception 'Please enter a reason for your leave.';
    end if;
  end if;

  if submitting then
    -- the route comes from the requester's role in the database, never from the client
    new.approval_route := public._approval_route(new.user_id);
    if auth.uid() is not null then
      perform public._require_approver(new.user_id, new.approval_route);
    end if;
    new.submitted_at      := case when tg_op = 'UPDATE' then coalesce(old.submitted_at, now()) else now() end;
    new.last_submitted_at := now();
    new.decided_by := null; new.decided_at := null; new.decision_note := null;
  elsif tg_op = 'UPDATE' then
    -- owned by the workflow; only trusted re-routing may move a pending request
    new.approval_route    := case when public._routing_internal() then new.approval_route else old.approval_route end;
    new.submitted_at      := old.submitted_at;
    new.last_submitted_at := old.last_submitted_at;
  else
    new.approval_route := null; new.submitted_at := null; new.last_submitted_at := null;
  end if;

  if tg_op = 'INSERT'
     or (old.start_date, old.end_date, old.half) is distinct from (new.start_date, new.end_date, new.half) then
    wd := public.working_days(new.start_date, new.end_date);
    if new.half <> 'none' then
      if new.start_date <> new.end_date then raise exception 'Half-day leave must be a single day.'; end if;
      new.days := case when wd > 0 then 0.5 else 0 end;
    else
      new.days := wd;
    end if;
    if new.days = 0 then
      raise exception 'These dates contain no working days (weekends and holidays only).';
    end if;
  else
    new.days := old.days;
  end if;

  needs_check := new.status = 'pending'
    and (tg_op = 'INSERT' or old.status is distinct from 'pending'
         or old.start_date <> new.start_date or old.end_date <> new.end_date or old.type <> new.type);
  if needs_check then
    perform pg_advisory_xact_lock(hashtextextended(new.user_id::text || ':' || new.type::text, 0));
    if exists (select 1 from public.leave_requests l
               where l.user_id = new.user_id and l.id <> new.id
                 and l.status in ('pending','approved')
                 and l.start_date <= new.end_date and l.end_date >= new.start_date
                 and not (l.half <> 'none' and new.half <> 'none'
                          and l.start_date = new.start_date and l.end_date = new.end_date
                          and l.half <> new.half)) then
      raise exception 'This overlaps another pending or approved leave request.';
    end if;
    perform public._assert_leave_balance(new.user_id, new.type, new.start_date, new.end_date, new.half, new.days, new.id);
  end if;
  return new;
end $$;

create or replace function public.leave_after_write() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  who   text;
  role_ public.app_role;
  txt   text;
  resub boolean;
  appr  uuid;
begin
  if new.status = 'pending' and (tg_op = 'INSERT' or old.status is distinct from 'pending') then
    resub := tg_op = 'UPDATE' and old.submitted_at is not null;
    select full_name, role into who, role_ from public.profiles where id = new.user_id;
    perform public._log_leave(new.id, new.user_id, case when resub then 'Resubmitted' else 'Submitted' end,
                              case when tg_op = 'INSERT' then null else old.status::text end, 'pending');
    txt := format('%s (%s) %s %s day(s) of %s leave (%s to %s).',
                  who, public._role_label(role_), case when resub then 'resubmitted a request for' else 'requested' end,
                  new.days, new.type, new.start_date, new.end_date);
    perform public._notify_route(new.user_id, new.approval_route, 'approval', txt, '/approvals');
    appr := public._assigned_approver(new.user_id);
    perform public._audit(case when resub then 'Leave resubmitted' else 'Leave submitted' end,
                          format('%s — %s %s to %s (to %s %s)', who, new.type, new.start_date, new.end_date,
                                 public._route_label(new.approval_route),
                                 coalesce((select full_name from public.profiles where id = appr), '—')));
  end if;
  return null;
end $$;

create or replace function public.decide_leave(p_id uuid, p_decision text, p_note text default '')
returns void
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  owner uuid;
  r     public.leave_requests;
  route text;
  actor text;
  emp   text;
  label text;
  note  text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_decision not in ('approved','rejected','changes') then raise exception 'Invalid decision.'; end if;
  select user_id into owner from public.leave_requests where id = p_id;
  if not found then raise exception 'Leave request not found.'; end if;
  -- lock both profiles first so the reporting line cannot change mid-decision
  perform 1 from public.profiles where id in (owner, me) order by id for share;
  select * into r from public.leave_requests where id = p_id for update;
  if r.user_id = me then raise exception 'You cannot decide your own leave request.'; end if;
  route := public._approval_route(r.user_id);
  if not public.can_decide_request(r.user_id, route) then
    raise exception '%', public._decide_refusal(r.user_id);
  end if;
  if r.status <> 'pending' then raise exception 'This request is no longer pending.'; end if;
  if p_decision <> 'approved' and note is null then
    raise exception 'Please add a note so the employee knows why.';
  end if;

  if p_decision = 'approved' then
    perform pg_advisory_xact_lock(hashtextextended(r.user_id::text || ':' || r.type::text, 0));
    perform public._assert_leave_balance(r.user_id, r.type, r.start_date, r.end_date, r.half, r.days, r.id);
  end if;

  update public.leave_requests
     set status = p_decision::public.leave_status, decided_by = me, decided_at = now(), decision_note = note
   where id = p_id;

  label := case p_decision when 'approved' then 'Approved' when 'rejected' then 'Rejected' else 'Changes requested' end;
  perform public._log_leave(p_id, r.user_id, label, 'pending', p_decision, coalesce(note, ''));

  if p_decision = 'approved' then
    perform public.sync_leave_time_records(p_id, false);
  else
    perform public.revoke_leave_time_records(p_id);
  end if;

  select full_name into actor from public.profiles where id = me;
  select full_name into emp   from public.profiles where id = r.user_id;
  perform public._notify(r.user_id,
    case p_decision when 'approved' then 'leave_approved' when 'rejected' then 'leave_rejected' else 'changes' end,
    format('%s (%s) %s your %s leave (%s to %s).%s', actor, public._route_label(route),
           case p_decision when 'approved' then 'approved' when 'rejected' then 'rejected' else 'requested changes on' end,
           r.type, r.start_date, r.end_date,
           case when note is null then '' else ' "' || note || '"' end),
    case when p_decision = 'changes' then '/leave?edit=' || p_id else '/leave?tab=history' end);
  perform public._audit('Leave ' || lower(label), format('%s — %s %s to %s', emp, r.type, r.start_date, r.end_date));
end $$;

create or replace function public.cancel_leave(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  r public.leave_requests;
  who text;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  select * into r from public.leave_requests where id = p_id and user_id = me for update;
  if not found then raise exception 'Leave request not found.'; end if;
  if r.status = 'approved' then
    raise exception 'Approved leave cannot be cancelled directly. Request a cancellation instead.';
  end if;
  if r.status not in ('draft','pending','changes') then raise exception 'This request cannot be cancelled.'; end if;
  update public.leave_requests set status = 'cancelled' where id = p_id;
  perform public._log_leave(p_id, me, 'Cancelled', r.status::text, 'cancelled');
  select full_name into who from public.profiles where id = me;
  if r.status = 'pending' then
    perform public._notify_approvers(me, 'info',
      format('%s cancelled %s leave (%s to %s).', who, r.type, r.start_date, r.end_date), '/approvals');
  end if;
  perform public._audit('Leave cancelled', format('%s — %s %s to %s', who, r.type, r.start_date, r.end_date));
end $$;

-- =====================================================================
-- 7. Daily timesheets (latest 0006 / 0005 definitions + new hierarchy)
-- =====================================================================
create or replace function public.timesheet_day_editable(p_user uuid, p_date date) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(
    p_user = auth.uid() and public.is_member() and public._has_personal_workflow(p_user) and
    case
      when s.id is null           then public.timesheet_date_open(p_user, p_date)
      when s.status = 'draft'     then public.timesheet_date_open(p_user, p_date)
      when s.status = 'changes'   then true
      when s.status = 'submitted' then s.reviewed_at is null and now() < s.edit_until
      else false
    end, false)
  from (select 1) one
  left join public.daily_timesheets s on s.user_id = p_user and s.work_date = p_date
$$;

create or replace function public.submit_timesheet_day(p_date date default null) returns int
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  d     date := coalesce(p_date, public.org_today());
  s     public.daily_timesheets;
  n     int;
  who   text;
  role_ public.app_role;
  route text;
  resub boolean;
  appr  uuid;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not public._has_personal_workflow(me) then
    raise exception 'The CEO does not have a personal timesheet.';
  end if;
  if not exists (select 1 from public.profiles where id = me and tracks_time) then
    raise exception 'Time tracking is not switched on for your account.';
  end if;

  select * into s from public.daily_timesheets where user_id = me and work_date = d for update;
  if not found then raise exception 'There are no entries to submit for %.', d; end if;

  if s.status = 'draft' then
    if not public.timesheet_date_open(me, d) then
      raise exception 'The timesheet for % is outside the backdating window and can no longer be submitted.', d;
    end if;
    resub := false;
  elsif s.status = 'changes' then
    resub := true;
  elsif s.status = 'submitted' then
    raise exception 'The timesheet for % has already been submitted. Each day can only be submitted once.', d;
  else
    raise exception 'The timesheet for % has already been reviewed.', d;
  end if;

  select count(*) into n from public.time_entries where user_id = me and work_date = d;
  if n = 0 then raise exception 'Add at least one entry before submitting.'; end if;
  if exists (select 1 from public.time_entries
             where user_id = me and work_date = d
               and (coalesce(btrim(task), '') = '' or coalesce(btrim(description), '') = '')) then
    raise exception 'Every entry needs a task and a work description before the timesheet can be submitted.';
  end if;

  route := public._approval_route(me);
  perform public._require_approver(me, route);

  perform set_config('app.ts_internal', 'on', true);
  update public.daily_timesheets
     set status            = 'submitted',
         approval_route    = route,
         submitted_at      = coalesce(submitted_at, now()),
         last_submitted_at = now(),
         edit_until        = now() + interval '30 minutes',
         resubmissions     = resubmissions + case when resub then 1 else 0 end,
         reviewed_by = null, reviewed_at = null, review_note = null,
         updated_at        = now()
   where id = s.id;
  update public.time_entries
     set status = 'submitted', submitted_at = coalesce(submitted_at, now()), review_note = null
   where user_id = me and work_date = d and status in ('draft', 'changes', 'rejected');
  perform set_config('app.ts_internal', 'off', true);

  perform public._log_timesheet(s.id, me, d, case when resub then 'Resubmitted' else 'Submitted' end, s.status::text, 'submitted');

  select full_name, role into who, role_ from public.profiles where id = me;
  appr := public._assigned_approver(me);
  perform public._notify_route(me, route, 'approval',
    format('%s (%s) %s a timesheet for %s.', who, public._role_label(role_),
           case when resub then 'resubmitted' else 'submitted' end, d),
    '/approvals?tab=timesheets');
  perform public._audit(case when resub then 'Timesheet resubmitted' else 'Timesheet submitted' end,
                        format('%s — %s (%s entries, to %s %s)', who, d, n, public._route_label(route),
                               coalesce((select full_name from public.profiles where id = appr), '—')));
  return n;
end $$;

create or replace function public.decide_timesheet_day(p_user uuid, p_date date, p_decision text, p_note text default '')
returns void
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  s     public.daily_timesheets;
  route text;
  actor text;
  emp   text;
  label text;
  note  text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_decision not in ('approved', 'rejected', 'changes') then raise exception 'Invalid decision.'; end if;
  if p_user = me then raise exception 'You cannot review your own timesheet.'; end if;

  perform 1 from public.profiles where id in (p_user, me) order by id for share;
  select * into s from public.daily_timesheets where user_id = p_user and work_date = p_date for update;
  if not found or s.status <> 'submitted' then
    raise exception 'Nothing is waiting for review for this day.';
  end if;
  route := public._approval_route(p_user);
  if not public.can_decide_request(p_user, route) then
    raise exception '%', public._decide_refusal(p_user);
  end if;
  if p_decision <> 'approved' and note is null then
    raise exception 'Please add a note so the employee knows what to fix.';
  end if;

  perform set_config('app.ts_internal', 'on', true);
  update public.daily_timesheets
     set status = p_decision::public.entry_status, reviewed_by = me, reviewed_at = now(),
         review_note = note, updated_at = now()
   where id = s.id;
  update public.time_entries
     set status = p_decision::public.entry_status, review_note = note
   where user_id = p_user and work_date = p_date and status = 'submitted';
  perform set_config('app.ts_internal', 'off', true);

  label := case p_decision when 'approved' then 'Approved' when 'rejected' then 'Rejected' else 'Changes requested' end;
  perform public._log_timesheet(s.id, p_user, p_date, label, 'submitted', p_decision, coalesce(note, ''));

  select full_name into actor from public.profiles where id = me;
  select full_name into emp   from public.profiles where id = p_user;
  perform public._notify(p_user,
    case p_decision when 'approved' then 'ts_approved' else 'changes' end,
    format('%s (%s) %s your timesheet for %s.%s', actor, public._route_label(route),
           case p_decision when 'approved' then 'approved' when 'rejected' then 'rejected' else 'requested changes on' end,
           p_date, case when note is null then '' else ' "' || note || '"' end),
    case when p_decision = 'changes' then '/timesheet?correct=' || p_date else '/timesheet?tab=history' end);
  perform public._audit('Timesheet ' || lower(label), format('%s — %s', emp, p_date));
end $$;

-- =====================================================================
-- 8. Approved-leave cancellations and work/leave conflicts (0006 + hierarchy)
-- =====================================================================
create or replace function public._detect_leave_conflicts(p_leave uuid)
returns int
language plpgsql security definer set search_path = '' as $$
declare
  r      public.leave_requests;
  rec    record;
  cid    uuid;
  s      public.work_schedule;
  n      int := 0;
  who    text;
begin
  select * into r from public.leave_requests where id = p_leave;
  if not found or r.status <> 'approved' then return 0; end if;

  for rec in
    select l.work_date, l.leave_session,
           array_agg(t.id) as entry_ids
    from public.leave_time_records l
    join public.time_entries t
      on t.user_id = l.user_id and t.work_date = l.work_date
     and t.status in ('submitted', 'approved', 'changes', 'rejected', 'draft')
    where l.leave_request_id = p_leave and l.status = 'active'
    group by l.work_date, l.leave_session
  loop
    s := public.get_employee_work_schedule(r.user_id, rec.work_date);
    if exists (
      select 1 from public.time_entries t
      where t.id = any (rec.entry_ids)
        and public._entry_hits_leave(
              (extract(epoch from t.start_time) / 60)::int,
              (extract(epoch from t.end_time) / 60)::int,
              rec.leave_session, s)
    ) then
      insert into public.time_leave_conflicts (user_id, work_date, leave_request_id, conflict_type, status)
      values (r.user_id, rec.work_date, p_leave, 'work_on_leave', 'open')
      on conflict (user_id, work_date, leave_request_id) do update
        set status = case when public.time_leave_conflicts.status = 'resolved' and public.time_leave_conflicts.resolution_type = 'accepted'
                          then 'resolved' else 'open' end,
            updated_at = now()
      returning id into cid;

      insert into public.time_leave_conflict_entries (conflict_id, time_entry_id)
      select cid, t.id from public.time_entries t
      where t.id = any (rec.entry_ids)
        and public._entry_hits_leave(
              (extract(epoch from t.start_time) / 60)::int,
              (extract(epoch from t.end_time) / 60)::int,
              rec.leave_session, s)
      on conflict do nothing;
      n := n + 1;
    end if;
  end loop;

  if n > 0 then
    select full_name into who from public.profiles where id = r.user_id;
    perform public._notify(r.user_id, 'conflict',
      format('Your approved %s leave overlaps logged work on %s day(s). Please resolve the conflict.', r.type, n), '/timesheet?tab=week');
    -- the requester's CURRENT assigned approver (never a retired route)
    perform public._notify_approvers(r.user_id, 'conflict',
      format('%s has %s day(s) where approved leave overlaps logged work. Review the conflict.', who, n), '/approvals?tab=conflicts');
  end if;
  return n;
end $$;

create or replace function public.resolve_time_leave_conflict(p_id uuid, p_action text, p_note text default '')
returns void
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  owner uuid;
  c     public.time_leave_conflicts;
  note  text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_action not in ('accepted', 'timesheet_corrected', 'other') then raise exception 'Invalid resolution.'; end if;
  select user_id into owner from public.time_leave_conflicts where id = p_id;
  if not found then raise exception 'Conflict not found.'; end if;
  perform 1 from public.profiles where id in (owner, me) order by id for share;
  select * into c from public.time_leave_conflicts where id = p_id for update;
  if c.status <> 'open' then raise exception 'This conflict has already been resolved.'; end if;
  if c.user_id = me then raise exception 'You cannot resolve a conflict on your own timesheet.'; end if;
  if not public.can_decide_request(c.user_id, public._approval_route(c.user_id)) then
    raise exception 'Only the employee''s assigned approver can resolve this conflict.';
  end if;
  if note is null then raise exception 'Please add a note explaining how the conflict was resolved.'; end if;

  update public.time_leave_conflicts
     set status = 'resolved', resolution_type = p_action, resolution_note = note,
         resolved_by = me, resolved_at = now(), updated_at = now()
   where id = p_id;

  perform public._notify(c.user_id, 'info',
    format('A work/leave conflict on %s was resolved by your approver. "%s"', c.work_date, note), '/timesheet?tab=week');
  perform public._audit('Conflict resolved', format('%s on %s (%s)', (select full_name from public.profiles where id = c.user_id), c.work_date, p_action));
end $$;

create or replace function public.request_leave_cancellation(p_leave uuid, p_reason text)
returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  me     uuid := auth.uid();
  r      public.leave_requests;
  today  date := public.org_today();
  route  text;
  reason text := nullif(btrim(coalesce(p_reason, '')), '');
  who    text;
  new_id uuid;
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not public._has_personal_workflow(me) then
    raise exception 'The CEO does not have personal leave, so there is nothing to cancel.';
  end if;
  select * into r from public.leave_requests where id = p_leave for update;
  if not found or r.user_id <> me then raise exception 'Leave request not found.'; end if;
  if r.status <> 'approved' then raise exception 'Only approved leave can have a cancellation request.'; end if;
  if r.start_date <= today then
    raise exception 'This leave has already started. Approved leave can only be cancelled in advance — please contact HR for past or in-progress leave.';
  end if;
  if reason is null then raise exception 'Please give a reason for cancelling this leave.'; end if;
  if exists (select 1 from public.leave_cancellation_requests where leave_request_id = p_leave and status = 'pending') then
    raise exception 'A cancellation request for this leave is already waiting for a decision.';
  end if;

  -- the CURRENT hierarchy decides, not the route the leave had when approved
  route := public._approval_route(me);
  perform public._require_approver(me, route);
  insert into public.leave_cancellation_requests (leave_request_id, requested_by, request_reason, status, approval_route)
  values (p_leave, me, reason, 'pending', route) returning id into new_id;

  perform public._log_leave(p_leave, me, 'Cancellation requested', r.status::text, r.status::text, reason);
  select full_name into who from public.profiles where id = me;
  perform public._notify_route(me, route, 'approval',
    format('%s asked to cancel approved %s leave (%s to %s).', who, r.type, r.start_date, r.end_date), '/approvals?tab=cancellations');
  perform public._audit('Leave cancellation requested', format('%s — %s %s to %s (to %s)', who, r.type, r.start_date, r.end_date, public._route_label(route)));
  return new_id;
end $$;

create or replace function public.decide_leave_cancellation(p_id uuid, p_decision text, p_note text default '')
returns void
language plpgsql security definer set search_path = '' as $$
declare
  me    uuid := auth.uid();
  owner uuid;
  cr    public.leave_cancellation_requests;
  r     public.leave_requests;
  route text;
  actor text;
  emp   text;
  note  text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if p_decision not in ('approved', 'rejected') then raise exception 'Invalid decision.'; end if;
  select requested_by into owner from public.leave_cancellation_requests where id = p_id;
  if not found then raise exception 'Cancellation request not found.'; end if;
  perform 1 from public.profiles where id in (owner, me) order by id for share;
  select * into cr from public.leave_cancellation_requests where id = p_id for update;
  if cr.status <> 'pending' then raise exception 'This cancellation request has already been decided.'; end if;
  if cr.requested_by = me then raise exception 'You cannot decide your own cancellation request.'; end if;

  select * into r from public.leave_requests where id = cr.leave_request_id for update;
  if not found then raise exception 'Leave request not found.'; end if;

  route := public._approval_route(cr.requested_by);
  if not public.can_decide_request(cr.requested_by, route) then
    raise exception '%', public._decide_refusal(cr.requested_by);
  end if;
  if p_decision = 'rejected' and note is null then
    raise exception 'Please add a note so the employee knows why the cancellation was refused.';
  end if;

  update public.leave_cancellation_requests
     set status = p_decision, decided_by = me, decided_at = now(), decision_note = note, updated_at = now()
   where id = p_id;

  select full_name into actor from public.profiles where id = me;
  select full_name into emp   from public.profiles where id = cr.requested_by;

  if p_decision = 'approved' then
    if r.status = 'approved' then
      update public.leave_requests set status = 'cancelled', updated_at = now() where id = r.id;
      perform public._log_leave(r.id, r.user_id, 'Cancellation approved', 'approved', 'cancelled', coalesce(note, cr.request_reason));
      perform public.revoke_leave_time_records(r.id);
    end if;
    perform public._notify(cr.requested_by, 'leave_cancelled',
      format('%s (%s) approved cancelling your %s leave (%s to %s). Your balance has been restored.', actor,
             public._route_label(route), r.type, r.start_date, r.end_date), '/leave?tab=history');
    perform public._audit('Leave cancellation approved', format('%s — %s %s to %s', emp, r.type, r.start_date, r.end_date));
  else
    perform public._log_leave(r.id, r.user_id, 'Cancellation rejected', r.status::text, r.status::text, note);
    perform public._notify(cr.requested_by, 'info',
      format('%s (%s) declined to cancel your %s leave (%s to %s). It remains approved.%s', actor,
             public._route_label(route), r.type, r.start_date, r.end_date,
             case when note is null then '' else ' "' || note || '"' end), '/leave?tab=history');
    perform public._audit('Leave cancellation rejected', format('%s — %s %s to %s', emp, r.type, r.start_date, r.end_date));
  end if;
end $$;

-- =====================================================================
-- 9. Approval queue, history and counts
-- =====================================================================
-- Scope (enforced here):
--   HR, CHRO -> organisation-wide, READ-ONLY unless they are the assigned approver
--   anyone   -> requests of people they are the assigned approver for, and
--               requests they decided themselves (permanent history)
-- can_decide = pending AND the caller is the requester's assigned approver now.
drop function if exists public.approval_records(text, text, text, text, public.app_role, uuid, uuid, date, date, text, text, int, int, boolean);
create function public.approval_records(
  p_kind       text             default null,
  p_status     text             default null,
  p_q          text             default null,
  p_department text             default null,
  p_role       public.app_role  default null,
  p_project    uuid             default null,
  p_approver   uuid             default null,
  p_from       date             default null,
  p_to         date             default null,
  p_sort       text             default 'submitted',
  p_dir        text             default 'desc',
  p_limit      int              default 25,
  p_offset     int              default 0,
  p_actionable boolean          default false
) returns table (
  kind text, request_id uuid, owner_id uuid, owner_name text, owner_department text,
  owner_position text, owner_role public.app_role, route text, status text, raw_status text,
  submitted_at timestamptz, last_submitted_at timestamptz, decided_at timestamptz,
  approver_id uuid, approver_name text, decision_note text,
  leave_type public.leave_type, start_date date, end_date date, days numeric, half text, reason text,
  work_date date, edit_until timestamptz, resubmissions int,
  total_minutes numeric, entry_count int, projects text,
  can_decide boolean, assigned_approver_id uuid, assigned_approver_name text, total_count bigint
)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  me       uuid    := auth.uid();
  org_wide boolean := public.is_role('hr', 'chro');
  q        text    := nullif(btrim(coalesce(p_q, '')), '');
  dir_asc  boolean := lower(coalesce(p_dir, 'desc')) = 'asc';
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  p_limit  := least(greatest(coalesce(p_limit, 25), 1), 200);
  p_offset := greatest(coalesce(p_offset, 0), 0);

  return query
  with base as (
    select 'leave'::text as k, l.id, l.user_id, l.approval_route as rt,
           l.status::text as raw, l.submitted_at as sub, l.last_submitted_at as lsub,
           l.decided_at as dec, l.decided_by as dby, l.decision_note as dnote,
           l.type as ltype, l.start_date as sd, l.end_date as ed, l.days as dd, l.half as hf, l.reason as rs,
           null::date as wd, null::timestamptz as eu, 0 as resub
    from public.leave_requests l
    where l.status <> 'draft' and l.submitted_at is not null
      and (p_kind is null or p_kind = 'leave')
      and p_project is null
      and (p_from is null or l.end_date >= p_from)
      and (p_to   is null or l.start_date <= p_to)
    union all
    select 'timesheet', s.id, s.user_id, s.approval_route,
           s.status::text, s.submitted_at, s.last_submitted_at,
           s.reviewed_at, s.reviewed_by, s.review_note,
           null, null, null, null, null, null,
           s.work_date, s.edit_until, s.resubmissions
    from public.daily_timesheets s
    where s.status <> 'draft'
      and (p_kind is null or p_kind = 'timesheet')
      and (p_project is null or exists (select 1 from public.time_entries t
                                        where t.user_id = s.user_id and t.work_date = s.work_date and t.project_id = p_project))
      and (p_from is null or s.work_date >= p_from)
      and (p_to   is null or s.work_date <= p_to)
  ),
  scoped as (
    select b.*, o.full_name as oname, o.department as odept, o.position as opos, o.role as orole,
           public._required_approver_role(o.role)::text as cur_route,
           ap.id as appr_id, ap.full_name as appr_name,
           case b.raw when 'submitted' then 'pending' else b.raw end as st
    from base b
    join public.profiles o on o.id = b.user_id
    left join public.profiles ap
           on ap.id = o.manager_id and ap.active and ap.id <> o.id
          and ap.role = public._required_approver_role(o.role)
    where b.user_id <> me
      and (q is null or o.full_name ilike '%' || q || '%' or o.email ilike '%' || q || '%')
      and (p_department is null or o.department = p_department)
      and (p_role is null or o.role = p_role)
      and (p_approver is null or b.dby = p_approver)
  ),
  decorated as (
    select sc.*,
           case when sc.raw in ('pending', 'submitted') then sc.cur_route else coalesce(sc.rt, sc.cur_route) end as eff_route,
           coalesce(sc.raw in ('pending', 'submitted') and sc.cur_route is not null and sc.appr_id = me, false) as cd
    from scoped sc
    where (org_wide or sc.appr_id = me or sc.dby = me)
      and (p_status is null or sc.st = p_status)
  ),
  page as (
    select d.*, count(*) over () as total
    from decorated d
    where not p_actionable or d.cd
    order by
      case when dir_asc and p_sort = 'name' then d.oname end asc,
      case when not dir_asc and p_sort = 'name' then d.oname end desc,
      case when dir_asc then
        case p_sort when 'decided' then d.dec
                    when 'date'    then coalesce(d.wd, d.sd)::timestamptz
                    else d.sub end end asc nulls last,
      case when not dir_asc then
        case p_sort when 'decided' then d.dec
                    when 'date'    then coalesce(d.wd, d.sd)::timestamptz
                    else d.sub end end desc nulls last,
      d.id
    limit p_limit offset p_offset
  )
  select pg.k, pg.id, pg.user_id, pg.oname, pg.odept, pg.opos, pg.orole, pg.eff_route, pg.st, pg.raw,
         pg.sub, pg.lsub, pg.dec, pg.dby, a.full_name, pg.dnote,
         pg.ltype, pg.sd, pg.ed, pg.dd, pg.hf, pg.rs,
         pg.wd, pg.eu, pg.resub,
         agg.mins, coalesce(agg.n, 0)::int, agg.codes,
         pg.cd, pg.appr_id, pg.appr_name, pg.total
  from page pg
  left join public.profiles a on a.id = pg.dby
  left join lateral (
    select sum(extract(epoch from (t.end_time - t.start_time)) / 60 - t.break_min)::numeric as mins,
           count(*)::int as n,
           string_agg(distinct pj.code, ', ' order by pj.code) as codes
    from public.time_entries t
    join public.projects pj on pj.id = t.project_id
    where pg.k = 'timesheet' and t.user_id = pg.user_id and t.work_date = pg.wd
  ) agg on true
  order by
    case when dir_asc and p_sort = 'name' then pg.oname end asc,
    case when not dir_asc and p_sort = 'name' then pg.oname end desc,
    case when dir_asc then
      case p_sort when 'decided' then pg.dec when 'date' then coalesce(pg.wd, pg.sd)::timestamptz else pg.sub end end asc nulls last,
    case when not dir_asc then
      case p_sort when 'decided' then pg.dec when 'date' then coalesce(pg.wd, pg.sd)::timestamptz else pg.sub end end desc nulls last,
    pg.id;
end $$;

-- What the logged-in user can act on right now (badges, dashboards). Same rule as deciding.
drop function if exists public.approval_counts();
create function public.approval_counts()
returns table (leave_pending int, timesheet_pending int, cancellation_pending int, conflict_pending int)
language sql stable security definer set search_path = '' as $$
  with me as (select auth.uid() as id where public.is_member())
  select
    (select count(*)::int from public.leave_requests l, me
      where l.status = 'pending' and l.user_id <> me.id and public._assigned_approver(l.user_id) = me.id),
    (select count(*)::int from public.daily_timesheets s, me
      where s.status = 'submitted' and s.user_id <> me.id and public._assigned_approver(s.user_id) = me.id),
    (select count(*)::int from public.leave_cancellation_requests c, me
      where c.status = 'pending' and c.requested_by <> me.id and public._assigned_approver(c.requested_by) = me.id),
    (select count(*)::int from public.time_leave_conflicts c, me
      where c.status = 'open' and c.user_id <> me.id and public._assigned_approver(c.user_id) = me.id)
$$;

-- People and pending requests that currently have NO valid approver (for HR,
-- the CHRO, the CEO and operators to correct on the People page).
create or replace function public.approval_routing_issues()
returns table (issue text, profile_id uuid, full_name text, role public.app_role,
               request_kind text, request_id uuid, detail text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is not null and not public.is_role('hr', 'chro', 'ceo') then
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

-- =====================================================================
-- 10. Other role-dependent functions (latest definitions, new roles)
-- =====================================================================
create or replace function public.leave_balance(p_user uuid, p_year int default extract(year from current_date)::int)
returns table (type public.leave_type, allocated numeric, used numeric, pending numeric, remaining numeric)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not (p_user = auth.uid() or public.manages(p_user) or public.is_role('hr', 'chro', 'ceo')) then
    raise exception 'Not allowed.';
  end if;
  return query select * from public._leave_balance(p_user, p_year);
end $$;

create or replace function public.org_overview(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  today date := public.org_today();
  res   jsonb;
begin
  if not public.is_role('hr', 'chro', 'ceo') then raise exception 'Not allowed.'; end if;
  with away as (
    select distinct l.user_id from public.leave_requests l
    where l.status = 'approved' and today between l.start_date and l.end_date
  ),
  hours as (
    select t.project_id,
           sum(extract(epoch from (t.end_time - t.start_time)) / 3600 - t.break_min / 60.0) as h
    from public.time_entries t where t.status = 'approved' group by t.project_id
  )
  select jsonb_build_object(
    'active_employees', (select count(*) from public.profiles where active),
    'away_today', (select count(*) from away a join public.profiles p on p.id = a.user_id and p.active),
    'by_department', coalesce((
      select jsonb_agg(jsonb_build_object('department', d, 'headcount', n, 'away_today', a) order by n desc, d)
      from (select coalesce(nullif(btrim(p.department), ''), 'Unassigned') as d, count(*) as n,
                   count(*) filter (where p.id in (select user_id from away)) as a
            from public.profiles p where p.active group by 1) x), '[]'::jsonb),
    'by_role', coalesce((
      select jsonb_object_agg(role, n) from (select role, count(*) as n from public.profiles where active group by role) r), '{}'::jsonb),
    'leave', (
      select jsonb_build_object(
        'pending',       count(*) filter (where status = 'pending'),
        'approved',      count(*) filter (where status = 'approved' and decided_at >= p_from and decided_at < p_to + 1),
        'rejected',      count(*) filter (where status = 'rejected' and decided_at >= p_from and decided_at < p_to + 1),
        'changes',       count(*) filter (where status = 'changes'  and decided_at >= p_from and decided_at < p_to + 1),
        'approved_days', coalesce(sum(days) filter (where status = 'approved' and start_date between p_from and p_to), 0))
      from public.leave_requests),
    'timesheets', (
      select jsonb_build_object(
        'pending',  count(*) filter (where status = 'submitted'),
        'approved', count(*) filter (where status = 'approved' and reviewed_at >= p_from and reviewed_at < p_to + 1),
        'rejected', count(*) filter (where status = 'rejected' and reviewed_at >= p_from and reviewed_at < p_to + 1),
        'changes',  count(*) filter (where status = 'changes'  and reviewed_at >= p_from and reviewed_at < p_to + 1))
      from public.daily_timesheets),
    'approved_hours', (
      select coalesce(round(sum(extract(epoch from (t.end_time - t.start_time)) / 3600 - t.break_min / 60.0)::numeric, 1), 0)
      from public.time_entries t where t.status = 'approved' and t.work_date between p_from and p_to),
    'projects', (
      select jsonb_build_object(
        'active',      count(*) filter (where p.status = 'active'),
        'archived',    count(*) filter (where p.status = 'archived'),
        'overdue',     count(*) filter (where p.status = 'active' and p.deadline < today),
        'over_budget', count(*) filter (where p.status = 'active' and p.planned_hours > 0
                                         and p.prior_hours + coalesce(h.h, 0) > p.planned_hours))
      from public.projects p left join hours h on h.project_id = p.id)
  ) into res;
  return res;
end $$;

create or replace function public.leave_sync_report()
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare res jsonb;
begin
  if not public.is_role('hr', 'chro', 'ceo') then raise exception 'Not allowed.'; end if;
  select jsonb_build_object(
    'approved_leave_requests', (select count(*) from public.leave_requests where status = 'approved'),
    'active_leave_records',    (select count(*) from public.leave_time_records where status = 'active'),
    'revoked_leave_records',   (select count(*) from public.leave_time_records where status = 'revoked'),
    'approved_leave_without_records', (
      select count(*) from public.leave_requests r
      where r.status = 'approved'
        and not exists (select 1 from public.leave_time_records l where l.leave_request_id = r.id and l.status = 'active')
        and public.working_days(r.start_date, r.end_date) > 0),
    'historical_estimates', (select count(*) from public.leave_time_records where status = 'active' and historical_estimate),
    'open_conflicts',       (select count(*) from public.time_leave_conflicts where status = 'open'),
    'pending_cancellations',(select count(*) from public.leave_cancellation_requests where status = 'pending')
  ) into res;
  return res;
end $$;

-- Team clash preview: unchanged rule (same assigned approver, names only), and
-- nothing for the CEO, who has no personal leave.
create or replace function public.team_leave_clash(p_start date, p_end date, p_half text default 'none')
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  me_mgr uuid;
  empty  jsonb := jsonb_build_object('affected', 0, 'approved', 0, 'pending', 0, 'members', '[]'::jsonb);
  res    jsonb;
begin
  if auth.uid() is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  if not public._has_personal_workflow(auth.uid()) then return empty; end if;
  if p_end < p_start then return empty; end if;
  if p_end - p_start > 400 then raise exception 'Date range is too long.'; end if;
  select manager_id into me_mgr from public.profiles where id = auth.uid();

  with team as (
    select p.id, p.full_name from public.profiles p
    where p.active and p.id <> auth.uid()
      and p.manager_id is not distinct from me_mgr and me_mgr is not null
  ),
  ov as (
    select t.full_name, l.status, l.start_date, l.end_date, l.half
    from team t
    join public.leave_requests l on l.user_id = t.id
     and l.status in ('pending', 'approved')
     and l.start_date <= p_end and l.end_date >= p_start
     and not (p_half <> 'none' and l.half <> 'none'
              and l.start_date = p_start and l.end_date = p_end and p_start = p_end and l.half <> p_half)
  )
  select jsonb_build_object(
    'affected', count(distinct full_name),
    'approved', count(*) filter (where status = 'approved'),
    'pending',  count(*) filter (where status = 'pending'),
    'members',  coalesce(jsonb_agg(jsonb_build_object(
                   'name', full_name, 'status', status, 'start_date', start_date, 'end_date', end_date,
                   'half', case when half = 'none' then null else half end) order by start_date), '[]'::jsonb)
  ) into res from ov;
  return coalesce(res, empty);
end $$;

-- Availability: HR / CHRO / CEO everyone; an approver their assigned reports; everyone themselves.
create or replace function public.team_availability(p_date date)
returns table (
  user_id uuid, working_minutes int, leave_minutes int, available_minutes int,
  full_leave boolean, am_leave boolean, pm_leave boolean,
  holiday boolean, non_working boolean, pending_leave boolean, open_conflict boolean
)
language plpgsql stable security definer set search_path = '' as $$
declare
  me       uuid := auth.uid();
  sees_all boolean := public.is_role('hr', 'chro', 'ceo');
begin
  if me is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  return query
  select p.id,
         public.employee_working_minutes(p.id, p_date),
         public.employee_leave_minutes(p.id, p_date),
         public.employee_available_minutes(p.id, p_date),
         exists (select 1 from public.leave_time_records r where r.user_id = p.id and r.work_date = p_date and r.status = 'active' and r.leave_session = 'full'),
         exists (select 1 from public.leave_time_records r where r.user_id = p.id and r.work_date = p_date and r.status = 'active' and r.leave_session = 'AM'),
         exists (select 1 from public.leave_time_records r where r.user_id = p.id and r.work_date = p_date and r.status = 'active' and r.leave_session = 'PM'),
         exists (select 1 from public.holidays h where h.holiday_date = p_date),
         not (extract(isodow from p_date)::smallint = any ((public.get_employee_work_schedule(p.id, p_date)).work_days)),
         exists (select 1 from public.leave_requests l where l.user_id = p.id and l.status = 'pending' and l.start_date <= p_date and l.end_date >= p_date),
         exists (select 1 from public.time_leave_conflicts c where c.user_id = p.id and c.work_date = p_date and c.status = 'open')
  from public.profiles p
  where p.active and (
        sees_all
     or p.id = me
     or public._assigned_approver(p.id) = me)
  order by p.full_name;
end $$;

create or replace function public.set_employee_schedule(
  p_user uuid, p_effective_from date, p_work_days smallint[],
  p_day_start int, p_break_start int, p_break_end int, p_day_end int, p_note text default '')
returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  me     uuid := auth.uid();
  new_id uuid;
  who    text;
begin
  if me is null or not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can change working schedules.';
  end if;
  if not exists (select 1 from public.profiles where id = p_user and active) then
    raise exception 'Employee not found or inactive.';
  end if;
  insert into public.employee_work_schedules
    (user_id, effective_from, work_days, day_start_min, break_start_min, break_end_min, day_end_min, note, created_by)
  values (p_user, p_effective_from, p_work_days, p_day_start, p_break_start, p_break_end, p_day_end, coalesce(btrim(p_note), ''), me)
  on conflict (user_id, effective_from) do update
    set work_days = excluded.work_days, day_start_min = excluded.day_start_min,
        break_start_min = excluded.break_start_min, break_end_min = excluded.break_end_min,
        day_end_min = excluded.day_end_min, note = excluded.note, created_by = me, updated_at = now()
  returning id into new_id;

  select full_name into who from public.profiles where id = p_user;
  perform public._audit('Employee schedule set', format('%s — from %s', who, p_effective_from));
  if p_user <> me then
    perform public._notify(p_user, 'info', format('Your working schedule was updated, effective %s.', p_effective_from), '/timesheet');
  end if;
  return new_id;
end $$;

create or replace function public.clear_employee_schedule(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me  uuid := auth.uid();
  rec public.employee_work_schedules;
  who text;
begin
  if me is null or not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can change working schedules.';
  end if;
  select * into rec from public.employee_work_schedules where id = p_id;
  if not found then raise exception 'Schedule override not found.'; end if;
  delete from public.employee_work_schedules where id = p_id;
  select full_name into who from public.profiles where id = rec.user_id;
  perform public._audit('Employee schedule removed', format('%s — from %s', who, rec.effective_from));
end $$;

-- 0007's atomic policy save, now for HR and the CHRO (body otherwise unchanged).
create or replace function public.save_leave_policies(p_policies jsonb) returns void
language plpgsql security invoker set search_path = '' as $$
declare
  policy_count int := cardinality(enum_range(null::public.leave_type));
  updated_count int;
begin
  if not public.is_role('hr', 'chro') then
    raise exception 'Only HR or the CHRO can save leave policies.';
  end if;
  if jsonb_typeof(p_policies) is distinct from 'array' then
    raise exception 'Send the full set of leave policies.';
  end if;
  if jsonb_array_length(p_policies) <> policy_count or exists (
    select 1
    from jsonb_to_recordset(p_policies) as p(type public.leave_type, days_per_year numeric, note text)
    where p.type is null or p.days_per_year not between 0 and 365 or p.note is null or length(p.note) > 300
  ) then
    raise exception 'Enter a valid allowance and note for every leave type.';
  end if;

  update public.leave_policies as current_policy
     set days_per_year = p.days_per_year, note = p.note
    from jsonb_to_recordset(p_policies) as p(type public.leave_type, days_per_year numeric, note text)
   where current_policy.type = p.type;
  get diagnostics updated_count = row_count;
  if updated_count <> policy_count then
    raise exception 'Send one policy for each leave type.';
  end if;
end $$;

-- Project teams: the project's own PM, HR or the CHRO. (Project management never
-- implies leave/timesheet approval authority.)
create or replace function public.can_manage_project(p_project uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(public.is_member() and (
           public.is_role('hr', 'chro')
        or (public.is_role('pm') and exists (select 1 from public.projects p where p.id = p_project and p.pm_id = auth.uid()))),
         false)
$$;

-- =====================================================================
-- 11. Row Level Security (retired roles removed; same shapes as before)
-- =====================================================================
drop policy if exists settings_admin on public.org_settings;
create policy settings_admin on public.org_settings for update to authenticated
  using (public.is_role('chro')) with check (public.is_role('chro'));

drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles for update to authenticated
  using (id = auth.uid() or public.is_role('hr', 'chro', 'ceo'))
  with check (id = auth.uid() or public.is_role('hr', 'chro', 'ceo'));

drop policy if exists projects_insert on public.projects;
create policy projects_insert on public.projects for insert to authenticated
  with check (public.is_role('pm') and pm_id = auth.uid());
drop policy if exists projects_update on public.projects;
create policy projects_update on public.projects for update to authenticated
  using (public.is_role('pm') and pm_id = auth.uid())
  with check (public.is_role('pm') and pm_id = auth.uid());

drop policy if exists te_read on public.time_entries;
create policy te_read on public.time_entries for select to authenticated
  using (public.is_member() and (
         user_id = auth.uid()
      or public.manages(user_id)
      or public.is_role('hr', 'chro', 'ceo')
      or exists (select 1 from public.projects p where p.id = project_id and p.pm_id = auth.uid())));
drop policy if exists te_read_admin on public.time_entries;

drop policy if exists tr_read on public.timesheet_reviews;
create policy tr_read on public.timesheet_reviews for select to authenticated
  using (public.is_member() and (user_id = auth.uid() or public.manages(user_id) or public.is_role('hr', 'chro', 'ceo')));
drop policy if exists tr_read_admin on public.timesheet_reviews;

drop policy if exists dts_read on public.daily_timesheets;
create policy dts_read on public.daily_timesheets for select to authenticated
  using (public.is_member() and (user_id = auth.uid() or public.manages(user_id) or public.is_role('hr', 'chro', 'ceo')));
drop policy if exists dts_read_admin on public.daily_timesheets;

drop policy if exists lr_read on public.leave_requests;
create policy lr_read on public.leave_requests for select to authenticated
  using (public.is_member() and (user_id = auth.uid() or public.manages(user_id) or public.is_role('hr', 'chro', 'ceo')));
drop policy if exists lr_read_admin on public.leave_requests;

drop policy if exists lr_insert on public.leave_requests;
create policy lr_insert on public.leave_requests for insert to authenticated
  with check (public.is_member() and user_id = auth.uid() and public._has_personal_workflow(auth.uid())
              and status in ('draft', 'pending'));
drop policy if exists lr_update on public.leave_requests;
create policy lr_update on public.leave_requests for update to authenticated
  using (user_id = auth.uid() and public._has_personal_workflow(auth.uid()) and status in ('draft', 'changes'))
  with check (user_id = auth.uid() and public._has_personal_workflow(auth.uid()) and status in ('draft', 'pending'));

drop policy if exists lp_write on public.leave_policies;
create policy lp_write on public.leave_policies for update to authenticated
  using (public.is_role('hr', 'chro')) with check (public.is_role('hr', 'chro'));
drop policy if exists hol_insert on public.holidays;
create policy hol_insert on public.holidays for insert to authenticated with check (public.is_role('hr', 'chro'));
drop policy if exists hol_delete on public.holidays;
create policy hol_delete on public.holidays for delete to authenticated using (public.is_role('hr', 'chro'));

drop policy if exists audit_read on public.audit_logs;
create policy audit_read on public.audit_logs for select to authenticated using (public.is_role('ceo'));

drop policy if exists pm_read on public.project_members;
create policy pm_read on public.project_members for select to authenticated
  using (public.is_member() and (
         employee_id = auth.uid()
      or public.is_role('hr', 'chro', 'ceo')
      or exists (select 1 from public.projects p where p.id = project_id and p.pm_id = auth.uid())));

drop policy if exists ews_read on public.employee_work_schedules;
create policy ews_read on public.employee_work_schedules for select to authenticated
  using (public.is_member() and (user_id = auth.uid() or public.manages(user_id) or public.is_role('hr', 'chro', 'ceo')));

drop policy if exists ltr_read on public.leave_time_records;
create policy ltr_read on public.leave_time_records for select to authenticated
  using (public.is_member() and (user_id = auth.uid() or public.manages(user_id) or public.is_role('hr', 'chro', 'ceo')));

drop policy if exists tlc_read on public.time_leave_conflicts;
create policy tlc_read on public.time_leave_conflicts for select to authenticated
  using (public.is_member() and (user_id = auth.uid() or public.manages(user_id) or public.is_role('hr', 'chro', 'ceo')));

drop policy if exists lcr_read on public.leave_cancellation_requests;
create policy lcr_read on public.leave_cancellation_requests for select to authenticated
  using (public.is_member() and (requested_by = auth.uid() or public.manages(requested_by) or public.is_role('hr', 'chro', 'ceo')));

-- =====================================================================
-- 12. Migrate requests that are already waiting (no decisions are made)
-- =====================================================================
-- old route constraints only allowed ('manager', 'hr'); replaced below
alter table public.leave_requests drop constraint if exists leave_requests_route_chk;
alter table public.daily_timesheets drop constraint if exists daily_timesheets_route_chk;
alter table public.leave_cancellation_requests drop constraint if exists leave_cancellation_requests_approval_route_check;

do $mig$
begin
  create temporary table _pending_0008 on commit drop as
  select x.kind, x.id, x.user_id, x.rt as old_route,
         public._approval_route(x.user_id) as new_route,
         public._assigned_approver(x.user_id) as appr
  from (select 'Leave request'::text as kind, id, user_id, approval_route as rt from public.leave_requests where status = 'pending'
        union all
        select 'Timesheet', id, user_id, approval_route from public.daily_timesheets where status = 'submitted'
        union all
        select 'Leave cancellation', id, requested_by, approval_route from public.leave_cancellation_requests where status = 'pending') x;

  insert into public.audit_logs(actor_name, action, detail)
  select 'Update 0008 migration',
         case when t.appr is null then 'Pending request needs an approver' else 'Approval routing migrated' end,
         format('%s %s from %s (%s): route %s -> %s; approver: %s', t.kind, t.id, p.full_name, public._role_label(p.role),
                public._route_label(t.old_route), public._route_label(t.new_route),
                coalesce(a.full_name, 'NONE — correct the approver on the People page'))
  from _pending_0008 t
  join public.profiles p on p.id = t.user_id
  left join public.profiles a on a.id = t.appr
  where t.old_route is distinct from t.new_route or t.appr is null;

  insert into public.notifications(user_id, type, text, link)
  select t.appr, 'approval',
         format('%s pending request(s) were moved to you under the new approval hierarchy.', count(*)), '/approvals'
  from _pending_0008 t
  where t.appr is not null and t.old_route is distinct from t.new_route
  group by t.appr;

  perform set_config('app.routing_internal', 'on', true);
  update public.leave_requests l set approval_route = t.new_route
    from _pending_0008 t where t.kind = 'Leave request' and t.id = l.id and l.approval_route is distinct from t.new_route;
  update public.daily_timesheets s set approval_route = t.new_route
    from _pending_0008 t where t.kind = 'Timesheet' and t.id = s.id and s.approval_route is distinct from t.new_route;
  update public.leave_cancellation_requests c set approval_route = t.new_route
    from _pending_0008 t where t.kind = 'Leave cancellation' and t.id = c.id and c.approval_route is distinct from t.new_route;
  perform set_config('app.routing_internal', 'off', true);
end $mig$;

-- Route values: 'manager' | 'chro' | 'ceo'. 'hr' stays readable on FINISHED
-- historical records only; nothing actionable may carry it.
alter table public.leave_requests drop constraint if exists leave_requests_route_chk;
alter table public.leave_requests add constraint leave_requests_route_chk
  check (approval_route in ('manager', 'chro', 'ceo', 'hr') and (status <> 'pending' or approval_route <> 'hr'));
alter table public.daily_timesheets drop constraint if exists daily_timesheets_route_chk;
alter table public.daily_timesheets add constraint daily_timesheets_route_chk
  check (approval_route in ('manager', 'chro', 'ceo', 'hr') and (status <> 'submitted' or approval_route <> 'hr'));
alter table public.leave_cancellation_requests drop constraint if exists leave_cancellation_requests_approval_route_check;
alter table public.leave_cancellation_requests drop constraint if exists lcr_route_chk;
alter table public.leave_cancellation_requests add constraint lcr_route_chk
  check (approval_route in ('manager', 'chro', 'ceo', 'hr') and (status <> 'pending' or approval_route <> 'hr'));

-- =====================================================================
-- 13. Function privileges
-- =====================================================================
revoke execute on function
  public._required_approver_role(public.app_role), public._role_label(public.app_role), public._route_label(text),
  public._routing_internal(), public._has_personal_workflow(uuid), public._assigned_approver(uuid),
  public._approval_route(uuid), public._route_approvers(uuid, text), public._leave_approvers(uuid),
  public._require_approver(uuid, text), public._notify_route(uuid, text, text, text, text),
  public._notify_approvers(uuid, text, text, text), public._notify_leave_manager(uuid, text, text, text),
  public._decide_refusal(uuid), public._reconcile_pending(uuid, boolean),
  public.profiles_validate_hierarchy(), public.profiles_after_hierarchy_change(),
  public.time_entry_personal_guard(), public.daily_timesheet_personal_guard(), public.leave_personal_guard(),
  public._detect_leave_conflicts(uuid), public.operator_set_role(uuid, public.app_role, uuid, text),
  public.guard_profile_update(), public.handle_new_user()
from anon, authenticated, public;

-- _leave_manager was granted in 0004; approval authority is not for browsing.
revoke execute on function public._leave_manager(uuid) from anon, authenticated, public;

grant execute on function
  public.me_role(), public.is_member(), public.is_role(public.app_role[]), public.manages(uuid),
  public._has_personal_workflow(uuid),   -- used inside RLS policies (evaluated as the caller)
  public.can_decide_request(uuid, text), public.can_decide_leave(uuid),
  public.approval_records(text, text, text, text, public.app_role, uuid, uuid, date, date, text, text, int, int, boolean),
  public.approval_counts(), public.approval_routing_issues(),
  public.leave_balance(uuid, int), public.org_overview(date, date), public.leave_sync_report(),
  public.team_leave_clash(date, date, text), public.team_availability(date),
  public.set_employee_schedule(uuid, date, smallint[], int, int, int, int, text),
  public.clear_employee_schedule(uuid), public.save_leave_policies(jsonb), public.can_manage_project(uuid),
  public.decide_leave(uuid, text, text), public.cancel_leave(uuid),
  public.timesheet_day_editable(uuid, date), public.submit_timesheet_day(date),
  public.decide_timesheet_day(uuid, date, text, text),
  public.request_leave_cancellation(uuid, text), public.decide_leave_cancellation(uuid, text, text),
  public.resolve_time_leave_conflict(uuid, text, text)
to authenticated;

commit;

notify pgrst, 'reload schema';
