-- =====================================================================
-- 0010 — Restore the System Administrator role + 30-minute pending-leave
--        editing + permanent leave records (UPDATE 0010)
--
-- PREREQUISITES
--   * 0001 … 0009 applied. This file STOPS, changing nothing, if 0009 (the
--     approval-hierarchy rules) has not been applied yet. On environments that
--     are still on 0007, run 0008 and 0009 first (with their reviewed account
--     mapping — see docs/UPDATE-0008.md), then this file.
--
-- One transaction: it either all applies or nothing changes.
-- Never edits 0001–0009. Every function below is rebuilt from its LATEST
-- definition (0009) so no earlier improvement is lost.
--
-- THE EIGHT ACTIVE ROLES
--   employee  Employee              leader  Team Leader
--   pm        Project Manager       manager Manager
--   hr        Human Resources (HR)  chro    Chief Human Resources Officer
--   ceo       Chief Executive Officer
--   admin     System Administrator  (restored — the existing enum value)
--   'leadership' stays RETIRED (still in the enum for historical records).
--
-- BUSINESS vs TECHNICAL AUTHORITY
--   * The business approval hierarchy of 0009 is unchanged:
--       Employee / Team Leader / PM -> assigned Manager
--       Manager / HR                -> assigned CHRO
--       CHRO                        -> assigned CEO
--       CEO, System Administrator   -> no personal requests, no approver
--   * The System Administrator is the ONLY application-level authority for
--     accounts, roles (all eight, CEO and CHRO included), reporting lines,
--     activation, technical settings and the system audit log. The admin
--     has NO business approval authority (never an assigned approver).
--   * The CEO loses every technical / account-management permission 0009
--     gave it (role changes, People edits, audit log).
--
-- NO DATA IS PROMOTED. No existing account becomes an administrator by this
-- migration. The primary administrator (admin@gmail.com) is provisioned
-- afterwards by a trusted operator: see docs/UPDATE-0010.md.
-- =====================================================================

begin;

-- =====================================================================
-- 0. Pre-flight
-- =====================================================================
do $pre$
begin
  if to_regprocedure('public._routing_internal()') is null
     or not exists (select 1 from pg_constraint where conname = 'profiles_retired_roles_chk') then
    raise exception 'UPDATE 0010 STOPPED — nothing was changed. Apply 0008_organisation_approval_hierarchy.sql and 0009_organisation_approval_hierarchy_rules.sql first (see docs/UPDATE-0008.md), then run this file.';
  end if;
  if not exists (
    select 1 from pg_enum e join pg_type t on t.oid = e.enumtypid join pg_namespace n on n.oid = t.typnamespace
    where n.nspname = 'public' and t.typname = 'app_role' and e.enumlabel = 'admin') then
    raise exception 'UPDATE 0010 STOPPED — the app_role value ''admin'' is missing.';
  end if;
  -- 0009 guarantees this; refuse to run on an inconsistent database rather than guess.
  if exists (select 1 from public.profiles where role::text = 'leadership') then
    raise exception 'UPDATE 0010 STOPPED — nothing was changed. A profile still holds the retired Leadership role; complete the 0009 account mapping first.';
  end if;
end $pre$;

-- =====================================================================
-- 1. Role helpers
-- =====================================================================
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
           when 'admin'      then 'System Administrator'
           when 'leadership' then 'Leadership (retired role)'
           else 'Unknown'
         end
$$;

-- Roles outside the personal workflow: no timesheet, no leave, no approver.
create or replace function public._is_exempt_role(p_role public.app_role) returns boolean
language sql immutable set search_path = '' as $$
  select p_role in ('ceo', 'admin', 'leadership')
$$;

-- Only the retired Leadership role is never a member. Admin is active again.
create or replace function public.me_role() returns public.app_role
language sql stable security definer set search_path = '' as $$
  select role from public.profiles
  where id = auth.uid() and active and role <> 'leadership'
$$;

create or replace function public.is_member() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.profiles
                 where id = auth.uid() and active and role <> 'leadership')
$$;

-- "Is the signed-in user an ACTIVE System Administrator right now?"
create or replace function public.is_active_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(public.me_role() = 'admin', false)
$$;

-- Personal timesheet / leave: the six business roles only (never CEO or Admin).
create or replace function public._has_personal_workflow(p_user uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select not public._is_exempt_role(p.role) from public.profiles p where p.id = p_user), false)
$$;

-- =====================================================================
-- 2. Data constraints
-- =====================================================================
-- (There are no admin profiles at this point: 0009 removed them. Nothing is promoted.)
alter table public.profiles drop constraint if exists profiles_retired_roles_chk;
alter table public.profiles add constraint profiles_retired_roles_chk check (role <> 'leadership');

alter table public.profiles drop constraint if exists profiles_ceo_no_time_chk;
alter table public.profiles drop constraint if exists profiles_exempt_no_time_chk;
alter table public.profiles add constraint profiles_exempt_no_time_chk
  check (role not in ('ceo', 'admin') or not tracks_time);

alter table public.profiles drop constraint if exists profiles_ceo_no_approver_chk;
alter table public.profiles drop constraint if exists profiles_exempt_no_approver_chk;
alter table public.profiles add constraint profiles_exempt_no_approver_chk
  check (role not in ('ceo', 'admin') or manager_id is null);

-- =====================================================================
-- 3. Trusted sign-up exception for the allowed-email-domain rule
-- =====================================================================
-- A narrowly scoped, single-use, expiring allowance written ONLY by a trusted
-- operator (SQL editor / service role). It lets one named email address sign
-- up although it is outside org_settings.allowed_email_domain (e.g. the
-- primary administrator admin@gmail.com). It grants NO role: the account is an
-- ordinary Employee until an operator provisions it.
create table if not exists public.signup_provisioning_allowance (
  email      text primary key check (email = lower(btrim(email)) and email like '%_@_%'),
  purpose    text not null check (btrim(purpose) <> ''),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  used_at    timestamptz
);
alter table public.signup_provisioning_allowance enable row level security;
revoke all on public.signup_provisioning_allowance from anon, authenticated, public;

-- New sign-ups are always ordinary Employees. User-supplied metadata can set the
-- display name only — never a role. Nobody becomes an administrator by signing up
-- first, or by signing up with any particular email address.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  dom     text;
  allowed boolean := false;
begin
  select allowed_email_domain into dom from public.org_settings;
  if dom is not null and dom <> '' and lower(split_part(new.email, '@', 2)) <> lower(dom) then
    update public.signup_provisioning_allowance
       set used_at = now()
     where email = lower(btrim(new.email)) and used_at is null and expires_at > now()
    returning true into allowed;
    if not coalesce(allowed, false) then
      raise exception 'Sign-ups are limited to @% email addresses.', dom;
    end if;
    insert into public.audit_logs(actor_name, action, detail)
    values ('Database operator', 'Sign-up domain exception used',
            format('%s signed up outside @%s under an operator allowance (account starts as Employee)', lower(new.email), dom));
  end if;
  insert into public.profiles(id, email, full_name, role)
  values (new.id, new.email,
          coalesce(nullif(btrim(new.raw_user_meta_data ->> 'full_name'), ''), split_part(new.email, '@', 1)),
          'employee');
  return new;
end $$;

-- =====================================================================
-- 4. Profile rules: ONLY an active System Administrator manages accounts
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

  -- Your own profile: name only. Nobody raises (or removes) their own authority,
  -- administrators included.
  if old.id = me then
    if (new.role, new.manager_id, new.emp_no, new.department, new.team, new.position, new.tracks_time, new.active)
       is distinct from
       (old.role, old.manager_id, old.emp_no, old.department, old.team, old.position, old.tracks_time, old.active) then
      raise exception 'You can only change your name. Your role, approver and account settings are managed by the System Administrator.';
    end if;
    return new;
  end if;

  if r = 'admin' then
    return new;   -- every other rule is in profiles_validate_hierarchy (applies to everyone)
  end if;
  raise exception 'Only the System Administrator can change user accounts, roles, approvers or account status.';
end $$;

-- Reporting-line validation and account safety, for EVERYONE (app users and operators).
create or replace function public.profiles_validate_hierarchy() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  req   public.app_role;
  a     public.profiles;
  cur   uuid;
  depth int := 0;
  open_leave int;
  open_ts    int;
  open_cx    int;
begin
  if new.role = 'leadership' then
    raise exception 'The Leadership role has been retired. Choose one of: Employee, Team Leader, Project Manager, Manager, HR, CHRO, CEO, System Administrator.';
  end if;
  if new.role in ('ceo', 'admin') then new.tracks_time := false; end if;

  if tg_op = 'UPDATE' then
    -- keep at least one active CEO once one exists (serialised: concurrent removals cannot both pass)
    if old.role = 'ceo' and old.active and (new.role <> 'ceo' or not new.active) then
      perform pg_advisory_xact_lock(hashtextextended('stl:last-active:ceo', 0));
      if not exists (select 1 from public.profiles where role = 'ceo' and active and id <> old.id) then
        raise exception 'At least one active CEO must remain. Assign the new CEO first.';
      end if;
    end if;
    -- keep at least one active System Administrator once one exists
    if old.role = 'admin' and old.active and (new.role <> 'admin' or not new.active) then
      perform pg_advisory_xact_lock(hashtextextended('stl:last-active:admin', 0));
      if not exists (select 1 from public.profiles where role = 'admin' and active and id <> old.id) then
        raise exception 'At least one active System Administrator must remain. Assign another System Administrator first.';
      end if;
    end if;

    -- moving someone OUT of the personal workflow (to CEO / System Administrator)
    -- while they still have unresolved personal requests needs an explicit decision first
    if new.role in ('ceo', 'admin') and not public._is_exempt_role(old.role) then
      select count(*) into open_leave from public.leave_requests where user_id = new.id and status in ('draft', 'pending', 'changes');
      select count(*) into open_ts from public.daily_timesheets where user_id = new.id and status in ('draft', 'submitted', 'changes');
      select count(*) into open_cx from public.leave_cancellation_requests where requested_by = new.id and status = 'pending';
      if open_leave + open_ts + open_cx > 0 then
        raise exception '% still has unresolved personal requests (% leave, % timesheet day(s), % leave cancellation(s)). The % role has no personal timesheet or leave, so these must be decided, submitted or cancelled first. Nothing was changed.',
          new.full_name, open_leave, open_ts, open_cx, public._role_label(new.role);
      end if;
    end if;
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
        raise exception 'The % role has no approver. Leave the approver empty.', public._role_label(new.role);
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

-- The last active System Administrator can never be deleted (e.g. by deleting the
-- auth user, which cascades to the profile).
create or replace function public.profiles_protect_last_admin() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if old.role = 'admin' and old.active then
    perform pg_advisory_xact_lock(hashtextextended('stl:last-active:admin', 0));
    if not exists (select 1 from public.profiles where role = 'admin' and active and id <> old.id) then
      raise exception 'The last active System Administrator cannot be deleted. Assign another System Administrator first.';
    end if;
  end if;
  return old;
end $$;
drop trigger if exists profiles_protect_last_admin on public.profiles;
create trigger profiles_protect_last_admin before delete on public.profiles
  for each row execute function public.profiles_protect_last_admin();

-- =====================================================================
-- 5. Audit trail: richer administrative events, and immutability
-- =====================================================================
create or replace function public._actor_name() returns text
language sql stable security definer set search_path = '' as $$
  select coalesce((select full_name from public.profiles where id = auth.uid()), 'Database operator')
$$;

create or replace function public._audit_as_actor(p_action text, p_detail text) returns void
language sql security definer set search_path = '' as $$
  insert into public.audit_logs(actor_id, actor_name, action, detail)
  values (auth.uid(), public._actor_name(), p_action, p_detail)
$$;

-- Same triggers as 0001 (profiles, holidays, leave_policies, org_settings, projects);
-- profiles and org_settings now record previous and new values.
create or replace function public.audit_row_change() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  d     text;
  who   text;
  oldap text;
  newap text;
begin
  if tg_table_name = 'profiles' then
    if tg_op = 'INSERT' then
      perform public._audit_as_actor('User account created',
        format('%s <%s> — role %s, %s', new.full_name, new.email, public._role_label(new.role), case when new.active then 'active' else 'inactive' end));
      return null;
    end if;
    who := format('%s <%s>', new.full_name, new.email);
    if new.role is distinct from old.role then
      perform public._audit_as_actor(
        case new.role when 'ceo' then 'CEO role assigned'
                      when 'chro' then 'CHRO role assigned'
                      when 'admin' then 'System Administrator role assigned'
                      else 'Role changed' end,
        format('%s: %s -> %s', who, public._role_label(old.role), public._role_label(new.role)));
    end if;
    if new.manager_id is distinct from old.manager_id then
      select full_name into oldap from public.profiles where id = old.manager_id;
      select full_name into newap from public.profiles where id = new.manager_id;
      perform public._audit_as_actor('Reporting approver changed',
        format('%s: %s -> %s', who, coalesce(oldap, 'none'), coalesce(newap, 'none')));
    end if;
    if new.active is distinct from old.active then
      perform public._audit_as_actor(case when new.active then 'Account activated' else 'Account deactivated' end, who);
    end if;
    if new.tracks_time is distinct from old.tracks_time then
      perform public._audit_as_actor('Time tracking changed', format('%s: %s -> %s', who, old.tracks_time, new.tracks_time));
    end if;
    d := concat_ws('; ',
      case when new.full_name is distinct from old.full_name then format('name %s -> %s', old.full_name, new.full_name) end,
      case when new.emp_no is distinct from old.emp_no then format('employee no. %s -> %s', coalesce(old.emp_no, '—'), coalesce(new.emp_no, '—')) end,
      case when new.department is distinct from old.department then format('department %s -> %s', coalesce(old.department, '—'), coalesce(new.department, '—')) end,
      case when new.team is distinct from old.team then format('team %s -> %s', coalesce(old.team, '—'), coalesce(new.team, '—')) end,
      case when new.position is distinct from old.position then format('position %s -> %s', coalesce(old.position, '—'), coalesce(new.position, '—')) end);
    if d <> '' then
      perform public._audit_as_actor('Account details updated', format('%s: %s', who, d));
    end if;
  elsif tg_table_name = 'holidays' then
    d := case when tg_op = 'DELETE' then old.name || ' ' || old.holiday_date else new.name || ' ' || new.holiday_date end;
    perform public._audit('Holiday ' || lower(tg_op), d);
  elsif tg_table_name = 'leave_policies' then
    perform public._audit('Leave policy changed', format('%s = %s days', new.type, coalesce(new.days_per_year::text, 'unlimited')));
  elsif tg_table_name = 'org_settings' then
    d := concat_ws('; ',
      case when new.org_name is distinct from old.org_name then format('organisation name %s -> %s', old.org_name, new.org_name) end,
      case when new.timezone is distinct from old.timezone then format('time zone %s -> %s', old.timezone, new.timezone) end,
      case when new.hours_per_day is distinct from old.hours_per_day then format('hours per day %s -> %s', old.hours_per_day, new.hours_per_day) end,
      case when new.allowed_email_domain is distinct from old.allowed_email_domain then format('allowed email domain %s -> %s', coalesce(old.allowed_email_domain, 'any'), coalesce(new.allowed_email_domain, 'any')) end,
      case when new.work_days is distinct from old.work_days then format('working days %s -> %s', old.work_days, new.work_days) end,
      case when (new.day_start_min, new.day_end_min) is distinct from (old.day_start_min, old.day_end_min)
           then format('working hours %s-%s -> %s-%s min', old.day_start_min, old.day_end_min, new.day_start_min, new.day_end_min) end,
      case when (new.break_start_min, new.break_end_min) is distinct from (old.break_start_min, old.break_end_min)
           then format('break %s-%s -> %s-%s min', old.break_start_min, old.break_end_min, new.break_start_min, new.break_end_min) end,
      case when new.timesheet_backdate_days is distinct from old.timesheet_backdate_days
           then format('timesheet back-dating %s -> %s day(s)', old.timesheet_backdate_days, new.timesheet_backdate_days) end);
    if d <> '' then
      perform public._audit_as_actor('System settings changed', d);
    end if;
  elsif tg_table_name = 'projects' then
    perform public._audit('Project ' || lower(tg_op), format('%s %s', new.code, new.name));
  end if;
  return null;
end $$;

-- Audit rows are append-only for everyone using the app or the API. (App users
-- also have no INSERT/UPDATE/DELETE privilege on the table since 0002.)
create or replace function public._audit_immutable() returns trigger
language plpgsql set search_path = '' as $$
begin
  raise exception 'Audit log entries are permanent and cannot be changed or deleted.';
end $$;
drop trigger if exists audit_logs_immutable on public.audit_logs;
create trigger audit_logs_immutable before update or delete on public.audit_logs
  for each row execute function public._audit_immutable();
revoke insert, update, delete, truncate on public.audit_logs from anon, authenticated;

-- In-app account creation: the Auth user is created server-side; this records
-- WHICH administrator created it (the profile insert itself has no app actor).
create or replace function public.admin_record_account_created(p_profile uuid, p_method text default 'created with an initial password')
returns void
language plpgsql security definer set search_path = '' as $$
declare p public.profiles;
begin
  if not public.is_active_admin() then raise exception 'Only the System Administrator can create user accounts.'; end if;
  select * into p from public.profiles where id = p_profile;
  if not found then raise exception 'Profile not found.'; end if;
  if p.created_at < now() - interval '15 minutes' then raise exception 'This account was not just created.'; end if;
  perform public._audit_as_actor('User account created by System Administrator',
    format('%s <%s> — %s; role %s', p.full_name, p.email, left(coalesce(p_method, ''), 80), public._role_label(p.role)));
end $$;

-- For each approver: how many active people report to them and how many of those
-- people's requests are waiting (warns the administrator before a demotion / deactivation).
create or replace function public.admin_approver_impact()
returns table (approver_id uuid, reports int, pending_requests int)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_active_admin() then raise exception 'Not allowed.'; end if;
  return query
  select p.manager_id, count(*)::int,
         sum((select count(*) from public.leave_requests l where l.user_id = p.id and l.status = 'pending')
           + (select count(*) from public.daily_timesheets s where s.user_id = p.id and s.status = 'submitted')
           + (select count(*) from public.leave_cancellation_requests c where c.requested_by = p.id and c.status = 'pending'))::int
  from public.profiles p
  where p.manager_id is not null and p.active
  group by p.manager_id;
end $$;

-- =====================================================================
-- 6. Trusted operator provisioning (SQL editor or service role ONLY)
-- =====================================================================
-- Single-use, expiring permission for ONE email address to sign up outside the
-- allowed email domain. Grants no role.
create or replace function public.operator_allow_signup(p_email text, p_purpose text, p_valid_for interval default interval '1 hour')
returns void
language plpgsql security definer set search_path = '' as $$
declare e text := lower(btrim(coalesce(p_email, '')));
begin
  if auth.uid() is not null then
    raise exception 'operator_allow_signup is for a trusted database operator only (SQL editor or service role).';
  end if;
  if e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Enter a valid email address.'; end if;
  if coalesce(btrim(p_purpose), '') = '' then raise exception 'Give a purpose (who approved this and why).'; end if;
  if p_valid_for is null or p_valid_for <= interval '0' or p_valid_for > interval '24 hours' then
    raise exception 'The allowance must be valid for between 1 second and 24 hours.';
  end if;
  insert into public.signup_provisioning_allowance(email, purpose, expires_at)
  values (e, btrim(p_purpose), now() + p_valid_for)
  on conflict (email) do update set purpose = excluded.purpose, created_at = now(), expires_at = excluded.expires_at, used_at = null;
  insert into public.audit_logs(actor_name, action, detail)
  values ('Database operator', 'Sign-up domain exception granted', format('%s until %s — %s', e, now() + p_valid_for, btrim(p_purpose)));
end $$;

-- Read-only report before provisioning an administrator.
create or replace function public.admin_provisioning_preflight(p_email text default 'admin@gmail.com')
returns table (check_name text, ok boolean, detail text)
language plpgsql stable security definer set search_path = '' as $$
declare
  e   text := lower(btrim(coalesce(p_email, '')));
  uid uuid;
  p   public.profiles;
  dom text;
  n   int;
begin
  if auth.uid() is not null then
    raise exception 'This report is for a trusted database operator only.';
  end if;
  select u.id into uid from auth.users u where lower(u.email) = e limit 1;
  select allowed_email_domain into dom from public.org_settings;
  check_name := 'Supabase Authentication account exists'; ok := uid is not null;
  detail := case when uid is null then 'Create it first (Authentication -> Users -> Add user, or scripts/provision-admin.mjs).' else uid::text end;
  return next;
  if uid is null then
    check_name := 'Allowed email domain permits this address';
    ok := dom is null or dom = '' or lower(split_part(e, '@', 2)) = lower(dom)
          or exists (select 1 from public.signup_provisioning_allowance a where a.email = e and a.used_at is null and a.expires_at > now());
    detail := case when ok then coalesce('domain rule: ' || nullif(dom, ''), 'any domain allowed')
                   else format('Sign-ups are limited to @%s. Run: select public.operator_allow_signup(%L, ''<who approved this>'');', dom, e) end;
    return next;
  else
    select * into p from public.profiles where id = uid;
    check_name := 'Linked profile exists'; ok := found;
    detail := case when found then format('%s, role %s, %s', p.full_name, public._role_label(p.role), case when p.active then 'active' else 'inactive' end)
                   else 'operator_provision_admin will create the profile.' end;
    return next;
    if found then
      select (select count(*) from public.leave_requests where user_id = uid)
           + (select count(*) from public.daily_timesheets where user_id = uid)
           + (select count(*) from public.time_entries where user_id = uid) into n;
      check_name := 'Account has no prior history (otherwise confirm ownership)';
      ok := n = 0 and p.role = 'employee' and p.manager_id is null;
      detail := format('%s personal record(s); role %s. If this is the intended administrator, pass p_confirm_existing => true.', n, public._role_label(p.role));
      return next;
      select (select count(*) from public.leave_requests where user_id = uid and status in ('draft', 'pending', 'changes'))
           + (select count(*) from public.daily_timesheets where user_id = uid and status in ('draft', 'submitted', 'changes'))
           + (select count(*) from public.leave_cancellation_requests where requested_by = uid and status = 'pending') into n;
      check_name := 'No unresolved personal requests'; ok := n = 0;
      detail := case when n = 0 then '' else format('%s unresolved request(s) must be decided, submitted or cancelled first.', n) end;
      return next;
    end if;
  end if;
  check_name := 'Active System Administrators'; ok := true;
  detail := coalesce((select string_agg(full_name || ' <' || email || '>', ', ') from public.profiles where role = 'admin' and active), 'none yet');
  return next;
end $$;

-- Provision (or confirm) a System Administrator on an EXISTING Supabase Auth account.
-- Never creates an Auth user, never sets or resets a password, never changes the user id.
create or replace function public.operator_provision_admin(
  p_email text default 'admin@gmail.com',
  p_full_name text default 'System Administrator',
  p_confirm_existing boolean default false,
  p_note text default '')
returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  e    text := lower(btrim(coalesce(p_email, '')));
  u    record;
  p    public.profiles;
  hist int;
begin
  if auth.uid() is not null then
    raise exception 'operator_provision_admin is for a trusted database operator only (SQL editor or service role).';
  end if;
  select id, email, raw_user_meta_data into u from auth.users where lower(email) = e limit 1;
  if not found then
    raise exception 'No Supabase Authentication account exists for %. Create or invite it first (Authentication -> Users), then run this again.', e;
  end if;

  select * into p from public.profiles where id = u.id;
  if not found then
    -- the Auth account predates the profile trigger: link a profile to the SAME user id
    insert into public.profiles(id, email, full_name, role, tracks_time)
    values (u.id, u.email, coalesce(nullif(btrim(p_full_name), ''), split_part(u.email, '@', 1)), 'employee', false)
    returning * into p;
  end if;

  if p.role = 'admin' and p.active then
    raise notice '% is already an active System Administrator. Nothing was changed.', e;
    return p.id;
  end if;

  select (select count(*) from public.leave_requests where user_id = p.id)
       + (select count(*) from public.daily_timesheets where user_id = p.id)
       + (select count(*) from public.time_entries where user_id = p.id) into hist;
  if not coalesce(p_confirm_existing, false) and (hist > 0 or p.role <> 'employee' or p.manager_id is not null) then
    raise exception 'The account % already exists with history (role %, % personal record(s)). Confirm it belongs to the intended administrator, then run again with p_confirm_existing => true. Nothing was changed.',
      e, public._role_label(p.role), hist;
  end if;

  update public.profiles
     set role = 'admin', manager_id = null, tracks_time = false, active = true,
         full_name = coalesce(nullif(btrim(p_full_name), ''), full_name)
   where id = p.id;

  update public.signup_provisioning_allowance set used_at = coalesce(used_at, now()) where email = e;
  insert into public.audit_logs(actor_name, action, detail)
  values ('Database operator', 'System Administrator provisioned',
          format('%s <%s> (user id preserved)%s', coalesce(nullif(btrim(p_full_name), ''), p.full_name), u.email,
                 case when coalesce(btrim(p_note), '') <> '' then ' — ' || btrim(p_note) else '' end));
  return p.id;
end $$;

-- =====================================================================
-- 7. Messages that pointed people at HR / the CHRO / the CEO for account fixes
-- =====================================================================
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
    raise exception 'You do not have an assigned % approver, so this request cannot be sent. Ask the System Administrator to assign one.', public._role_label(req);
  end if;
  select * into a from public.profiles where id = e.manager_id;
  if not a.active then
    raise exception 'Your assigned approver (%) is inactive, so this request cannot be sent. Ask the System Administrator to assign an active %.', a.full_name, public._role_label(req);
  end if;
  raise exception 'Your assigned approver (%) is a %, but your requests must go to a %. Ask the System Administrator to correct your approver.',
    a.full_name, public._role_label(a.role), public._role_label(req);
end $$;

create or replace function public._decide_refusal(p_emp uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case public._approval_route(p_emp)
           when 'manager' then 'Only the requester''s assigned Manager can decide this request.'
           when 'chro'    then 'Requests from Managers and HR are decided only by their assigned CHRO.'
           when 'ceo'     then 'Requests from the CHRO are decided only by their assigned CEO.'
           else 'This request has no approval route. Ask the System Administrator to review the reporting assignment.'
         end
$$;

-- =====================================================================
-- 8. CEO and System Administrator: no personal timesheet or leave
-- =====================================================================
create or replace function public.time_entry_personal_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if public._ts_internal() then return new; end if;
  if not public._has_personal_workflow(new.user_id) and (tg_op = 'INSERT' or auth.uid() is not null) then
    raise exception 'The % role does not have a personal timesheet. Time entries cannot be created or edited for this account.',
      public._role_label((select role from public.profiles where id = new.user_id));
  end if;
  return new;
end $$;

create or replace function public.daily_timesheet_personal_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not public._has_personal_workflow(new.user_id) then
    raise exception 'The % role does not have a personal timesheet.',
      public._role_label((select role from public.profiles where id = new.user_id));
  end if;
  return new;
end $$;

create or replace function public.leave_personal_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
declare lbl text;
begin
  if public._has_personal_workflow(new.user_id) then return new; end if;
  lbl := public._role_label((select role from public.profiles where id = new.user_id));
  if tg_op = 'INSERT' then
    raise exception 'The % role does not have personal leave. Leave requests cannot be created for this account.', lbl;
  end if;
  -- Records from before someone became CEO / System Administrator are kept intact.
  -- The account may only withdraw them (cancel), never edit or resubmit.
  if auth.uid() is not null and not public._routing_internal() and old.user_id = auth.uid() and new.status <> 'cancelled' then
    raise exception 'The % role does not have personal leave. This request can only be cancelled.', lbl;
  end if;
  return new;
end $$;

-- submit_timesheet_day: 0009 body, generic exempt-role message.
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
    raise exception 'The % role does not have a personal timesheet.', public._role_label(public.me_role());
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

-- request_leave_cancellation: 0009 body, generic exempt-role message.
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
    raise exception 'The % role does not have personal leave, so there is nothing to cancel.', public._role_label(public.me_role());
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

-- =====================================================================
-- 9. Leave: 30-minute editing window for submitted, pending requests
-- =====================================================================
-- edit_until = latest genuine (re)submission + 30 minutes, set by the database.
-- Not writable by app users (no column privilege) and forced by the trigger.
alter table public.leave_requests add column if not exists edit_until timestamptz;
update public.leave_requests
   set edit_until = last_submitted_at + interval '30 minutes'
 where edit_until is null and last_submitted_at is not null;

-- May the signed-in user edit this pending request right now? (owner, active,
-- personal workflow, pending, undecided, before the deadline)
create or replace function public.leave_request_editable(p_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((
    select l.user_id = auth.uid()
       and public.is_member()
       and public._has_personal_workflow(l.user_id)
       and l.status = 'pending'
       and l.decided_at is null
       and l.edit_until is not null
       and clock_timestamp() < l.edit_until
    from public.leave_requests l where l.id = p_id), false)
$$;

create or replace function public.leave_before_write() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  wd int;
  needs_check boolean;
  submitting boolean;
  editing_pending boolean := false;
  today date := public.org_today();
begin
  new.updated_at := now();
  submitting := new.status = 'pending' and (tg_op = 'INSERT' or old.status is distinct from 'pending');

  if tg_op = 'UPDATE' then
    if old.status = 'pending' and new.status = 'draft' then
      raise exception 'A submitted request cannot be turned back into a draft. Edit it within 30 minutes of submitting, or cancel it.';
    end if;
    editing_pending := old.status = 'pending' and new.status = 'pending' and not public._routing_internal()
      and (old.type, old.start_date, old.end_date, old.half, old.reason)
          is distinct from (new.type, new.start_date, new.end_date, new.half, new.reason);
    -- decided / cancelled requests are closed to their owner (defence in depth behind RLS)
    if auth.uid() is not null and not public._routing_internal()
       and old.status in ('approved', 'rejected', 'cancelled')
       and (old.type, old.start_date, old.end_date, old.half, old.reason)
           is distinct from (new.type, new.start_date, new.end_date, new.half, new.reason) then
      raise exception 'This leave request has already been %, so the editing window is closed.', old.status;
    end if;
    if editing_pending and auth.uid() is not null then
      -- OLD is the latest committed version (the row is locked by this UPDATE), and
      -- clock_timestamp() is the real time AFTER any wait for that lock.
      if old.user_id <> auth.uid() then
        raise exception 'Only the requester can edit this leave request.';
      end if;
      if old.decided_at is not null or old.edit_until is null or clock_timestamp() >= old.edit_until then
        raise exception 'The 30-minute editing window for this leave request has closed. You can cancel it instead.';
      end if;
    end if;
  end if;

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
    if (submitting or editing_pending) and coalesce(btrim(new.reason), '') = '' then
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
    new.edit_until        := now() + interval '30 minutes';
    new.decided_by := null; new.decided_at := null; new.decision_note := null;
  elsif tg_op = 'UPDATE' then
    -- owned by the workflow; only trusted re-routing may move a pending request.
    -- An ordinary edit never changes the submission timestamps or the deadline.
    new.approval_route    := case when public._routing_internal() then new.approval_route else old.approval_route end;
    new.submitted_at      := old.submitted_at;
    new.last_submitted_at := old.last_submitted_at;
    new.edit_until        := old.edit_until;
    if editing_pending and auth.uid() is not null then
      perform public._require_approver(new.user_id, old.approval_route);
    end if;
  else
    new.approval_route := null; new.submitted_at := null; new.last_submitted_at := null; new.edit_until := null;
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

  -- balance + overlap: on submission and on every content change of a pending
  -- request (dates, type AND half-day session / amount)
  needs_check := new.status = 'pending'
    and (tg_op = 'INSERT' or old.status is distinct from 'pending'
         or old.start_date <> new.start_date or old.end_date <> new.end_date
         or old.type <> new.type or old.half <> new.half or old.days <> new.days);
  if needs_check then
    -- per-person lock first (overlap spans all types), then the per-type lock decide_leave uses
    perform pg_advisory_xact_lock(hashtextextended(new.user_id::text || ':leave', 0));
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
    -- excludes this request itself: no double reservation when editing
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
  chg   text;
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
  elsif tg_op = 'UPDATE' and old.status = 'pending' and new.status = 'pending' and not public._routing_internal()
        and (old.type, old.start_date, old.end_date, old.half, old.reason)
            is distinct from (new.type, new.start_date, new.end_date, new.half, new.reason) then
    -- an edit inside the 30-minute window: same request, still pending, same deadline
    select full_name, role into who, role_ from public.profiles where id = new.user_id;
    chg := concat_ws('; ',
      case when old.type <> new.type then format('type %s -> %s', old.type, new.type) end,
      case when (old.start_date, old.end_date) is distinct from (new.start_date, new.end_date)
           then format('dates %s–%s -> %s–%s', old.start_date, old.end_date, new.start_date, new.end_date) end,
      case when old.half <> new.half then format('session %s -> %s', old.half, new.half) end,
      case when old.days <> new.days then format('days %s -> %s', old.days, new.days) end,
      case when old.reason is distinct from new.reason then 'reason updated' end);
    -- the reason text itself is never copied into history notes, notifications or the audit log
    perform public._log_leave(new.id, new.user_id, 'Edited', 'pending', 'pending', chg);
    perform public._notify_route(new.user_id, new.approval_route, 'approval',
      format('%s (%s) updated their pending leave request: now %s day(s) of %s leave (%s to %s). Review the updated details before deciding.',
             who, public._role_label(role_), new.days, new.type, new.start_date, new.end_date), '/approvals');
    perform public._audit('Leave request edited',
      format('%s — %s %s to %s (%s)', who, new.type, new.start_date, new.end_date, chg));
  end if;
  return null;
end $$;

-- decide_leave: 0009 body + optional p_expected (what the approver saw). If the
-- requester edited the request after the approver opened it, the decision is
-- refused so a stale screen can never approve materially changed details.
drop function if exists public.decide_leave(uuid, text, text);
create or replace function public.decide_leave(p_id uuid, p_decision text, p_note text default '', p_expected jsonb default null)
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
  if p_expected is not null and (
       (p_expected ->> 'type') is distinct from r.type::text
    or (p_expected ->> 'start_date')::date is distinct from r.start_date
    or (p_expected ->> 'end_date')::date is distinct from r.end_date
    or coalesce(p_expected ->> 'half', 'none') is distinct from r.half
    or (p_expected ? 'reason_md5' and (p_expected ->> 'reason_md5') is distinct from md5(coalesce(r.reason, '')))) then
    raise exception 'This leave request was edited by the requester after you opened it. Review the updated details and decide again.';
  end if;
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

-- Row Level Security for leave edits: drafts and changes-requested as before;
-- PENDING only while leave_request_editable() (owner, before the deadline).
drop policy if exists lr_update on public.leave_requests;
create policy lr_update on public.leave_requests for update to authenticated
  using (user_id = auth.uid() and public._has_personal_workflow(auth.uid())
         and (status in ('draft', 'changes') or (status = 'pending' and public.leave_request_editable(id))))
  with check (user_id = auth.uid() and public._has_personal_workflow(auth.uid()) and status in ('draft', 'pending'));

-- =====================================================================
-- 10. Leave requests are permanent: no deletion by anyone using the app/API
-- =====================================================================
drop policy if exists lr_delete on public.leave_requests;
revoke delete, truncate on public.leave_requests from anon, authenticated;

create or replace function public.leave_no_delete() returns trigger
language plpgsql set search_path = '' as $$
begin
  raise exception 'Leave requests are permanent records and cannot be deleted. Cancel the request instead.';
end $$;
drop trigger if exists leave_00_no_delete on public.leave_requests;
create trigger leave_00_no_delete before delete on public.leave_requests
  for each row execute function public.leave_no_delete();

-- =====================================================================
-- 11. Routing issues: System Administrator (fixes them), HR and CHRO (read-only)
-- =====================================================================
create or replace function public.approval_routing_issues()
returns table (issue text, profile_id uuid, full_name text, role public.app_role,
               request_kind text, request_id uuid, detail text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is not null and not public.is_role('admin', 'hr', 'chro') then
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
-- 12. Row Level Security: technical authority moves to the System Administrator
-- =====================================================================
-- technical organisation settings (name, time zone, email domain, working week,
-- breaks, back-dating): System Administrator only. HR policies stay with HR/CHRO
-- (leave_policies, holidays, employee schedules — unchanged).
drop policy if exists settings_admin on public.org_settings;
create policy settings_admin on public.org_settings for update to authenticated
  using (public.is_role('admin')) with check (public.is_role('admin'));

-- other people's accounts: System Administrator only (own name: everyone)
drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles for update to authenticated
  using (id = auth.uid() or public.is_role('admin'))
  with check (id = auth.uid() or public.is_role('admin'));

-- system audit log: System Administrator only, read-only
drop policy if exists audit_read on public.audit_logs;
create policy audit_read on public.audit_logs for select to authenticated using (public.is_role('admin'));

-- =====================================================================
-- 13. Function privileges
-- =====================================================================
revoke execute on function
  public._is_exempt_role(public.app_role), public._actor_name(), public._audit_as_actor(text, text),
  public._audit_immutable(), public.leave_no_delete(), public.profiles_protect_last_admin(),
  public.operator_allow_signup(text, text, interval), public.admin_provisioning_preflight(text),
  public.operator_provision_admin(text, text, boolean, text),
  public.handle_new_user(), public.guard_profile_update(), public.profiles_validate_hierarchy(),
  public.audit_row_change(), public.time_entry_personal_guard(), public.daily_timesheet_personal_guard(),
  public.leave_personal_guard(), public.leave_before_write(), public.leave_after_write(),
  public._require_approver(uuid, text), public._decide_refusal(uuid)
from anon, authenticated, public;

-- New functions get PostgreSQL's global PUBLIC execute grant (a per-schema default
-- privilege cannot remove it), so revoke it explicitly before granting.
revoke execute on function
  public.is_active_admin(), public.leave_request_editable(uuid), public.decide_leave(uuid, text, text, jsonb),
  public.admin_record_account_created(uuid, text), public.admin_approver_impact()
from anon, public;

grant execute on function
  public.me_role(), public.is_member(), public.is_active_admin(), public._has_personal_workflow(uuid),
  public.leave_request_editable(uuid),     -- used inside lr_update (evaluated as the caller)
  public.decide_leave(uuid, text, text, jsonb),
  public.approval_routing_issues(), public.admin_record_account_created(uuid, text), public.admin_approver_impact(),
  public.submit_timesheet_day(date), public.request_leave_cancellation(uuid, text)
to authenticated;

-- Trusted provisioning through the server-side service role (never the browser).
do $svc$
begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function
      public.operator_allow_signup(text, text, interval), public.admin_provisioning_preflight(text),
      public.operator_provision_admin(text, text, boolean, text), public.operator_set_role(uuid, public.app_role, uuid, text)
    to service_role;
  end if;
end $svc$;

commit;

notify pgrst, 'reload schema';
