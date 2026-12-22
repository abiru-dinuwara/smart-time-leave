-- =====================================================================
-- 0008 — Seven-role organisation hierarchy, STAGE 1 of 2 (role values)
--
-- Run AFTER 0001 … 0007. Then run 0009_organisation_approval_hierarchy_rules.sql.
--
-- WHY TWO FILES
--   PostgreSQL cannot use a new enum value in the same transaction that
--   added it ("unsafe use of new value"), and the Supabase CLI runs every
--   migration file in its own transaction. This file only ADDS the new role
--   values and the operator mapping table; it changes no data and grants no
--   permission. 0009 uses the new values and switches the hierarchy on.
--
-- WHAT THIS FILE DOES
--   1. Adds the role values 'leader' (Team Leader), 'chro' and 'ceo' to
--      public.app_role. The retired values 'leadership' and 'admin' stay
--      physically in the enum (PostgreSQL cannot drop enum values) but 0009
--      forbids them on every profile and gives them no permission.
--   2. Creates public.role_migration_plan: the OPERATOR-REVIEWED mapping of
--      existing accounts to the seven roles. 0009 refuses to run while any
--      ACTIVE Leadership/Admin account has no reviewed mapping.
--   3. Creates public.legacy_role_preflight(): the pre-migration list of
--      Leadership/Admin accounts and their planned mapping (operator only).
--
-- Safe on a live database: no row is changed, nothing is dropped.
-- =====================================================================

begin;

alter type public.app_role add value if not exists 'leader';
alter type public.app_role add value if not exists 'chro';
alter type public.app_role add value if not exists 'ceo';

-- ---------------------------------------------------------------------
-- Operator-reviewed account mapping (filled in by a trusted operator in the
-- SQL editor BEFORE running 0009). One row per profile whose role and/or
-- approver must be set by the migration. new_role is text here because the
-- new enum values cannot be used until this transaction commits.
--
--   new_role        : one of the seven active roles
--   new_manager_id  : the assigned approver after migration (NULL = none;
--                     must be NULL for 'ceo')
--   reviewed_by     : who approved this mapping (name / ticket reference)
-- ---------------------------------------------------------------------
create table if not exists public.role_migration_plan (
  profile_id     uuid primary key references public.profiles(id) on delete cascade,
  new_role       text not null check (new_role in ('employee', 'leader', 'pm', 'manager', 'hr', 'chro', 'ceo')),
  new_manager_id uuid references public.profiles(id) on delete set null,
  reviewed_by    text not null check (btrim(reviewed_by) <> ''),
  note           text not null default '',
  created_at     timestamptz not null default now(),
  applied_at     timestamptz,
  check (new_manager_id is distinct from profile_id),
  check (new_role <> 'ceo' or new_manager_id is null)
);

alter table public.role_migration_plan enable row level security;
-- no policies: only the database owner / service role can read or write it
revoke all on public.role_migration_plan from anon, authenticated, public;

-- ---------------------------------------------------------------------
-- Pre-migration report: every Leadership / Admin profile and its planned
-- mapping. Run in the SQL editor:  select * from public.legacy_role_preflight();
-- ---------------------------------------------------------------------
create or replace function public.legacy_role_preflight()
returns table (
  profile_id uuid, email text, full_name text, legacy_role text, active boolean,
  current_manager uuid, planned_role text, planned_manager uuid, reviewed_by text, status text
)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is not null then
    raise exception 'This report is for a trusted database operator only.';
  end if;
  return query
  select p.id, p.email, p.full_name, p.role::text, p.active, p.manager_id,
         m.new_role, m.new_manager_id, m.reviewed_by,
         case when m.profile_id is not null then 'mapped'
              when p.active then 'MAPPING REQUIRED'
              else 'inactive: becomes employee (stays inactive) unless mapped' end
  from public.profiles p
  left join public.role_migration_plan m on m.profile_id = p.id
  where p.role::text in ('leadership', 'admin')
  order by p.active desc, p.role::text, p.full_name;
end $$;

revoke execute on function public.legacy_role_preflight() from anon, authenticated, public;

commit;

notify pgrst, 'reload schema';
