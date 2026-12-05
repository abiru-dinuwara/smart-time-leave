'use server'

import { revalidatePath } from 'next/cache'
import { requireAdmin } from '@/lib/auth'
import { back } from '@/lib/flash'
import { UUID_RE } from '@/lib/approval-records'
import { createAuthAdmin } from '@/lib/supabase/admin'
import { isAppRole, routeForRole, type AppRole } from '@/lib/types'

const text = (f: FormData, k: string) => String(f.get(k) ?? '').trim()
const EMAIL_RE = /^[^@\s]+@[^@\s]+\.[^@\s]+$/

/** Optional/required text with a maximum length: never shortened (ADM-04, update 0011). */
function bounded(f: FormData, k: string, label: string, max: number, path: string) {
  const v = text(f, k)
  if (v.length > max) back(path, 'error', `${label} must be ${max} characters or fewer (${v.length} entered). Nothing was saved.`)
  return v
}

/** Only return to a People Management page (never an arbitrary URL). */
function returnPath(f: FormData, fallback = '/people') {
  const p = text(f, 'return_to')
  return /^\/people(\/(roles|hierarchy))?(\?[\w=&%.+-]*)?$/.test(p) ? p : fallback
}

/** Details + role + approver from the person form. Approver only when the role needs one. */
function readAccount(f: FormData, path: string) {
  const full_name = bounded(f, 'full_name', 'The name', 120, path)
  if (!full_name) back(path, 'error', 'A name is required.')
  const roleRaw = text(f, 'role')
  if (!isAppRole(roleRaw)) back(path, 'error', 'Choose one of the eight roles.')
  const role = roleRaw as AppRole
  const route = routeForRole(role)
  const managerRaw = text(f, 'manager_id')
  if (managerRaw && !UUID_RE.test(managerRaw)) back(path, 'error', 'Invalid approver.')
  // ADM-06: time tracking is an explicit Yes / No for every role with a personal workflow
  const tracks = text(f, 'tracks_time')
  if (route && tracks !== 'yes' && tracks !== 'no') back(path, 'error', 'Choose whether this person tracks time (Yes or No). Nothing was saved.')
  return {
    full_name,
    emp_no: bounded(f, 'emp_no', 'The employee number', 40, path) || null,
    department: bounded(f, 'department', 'The department', 120, path) || null,
    team: bounded(f, 'team', 'The team', 120, path) || null,
    position: bounded(f, 'position', 'The position', 120, path) || null,
    role,
    // CEO and System Administrator have no approver and never track time
    manager_id: route ? managerRaw || null : null,
    tracks_time: route ? tracks === 'yes' : false,
  }
}

/**
 * Update an account (System Administrator only, update 0010). The database is the
 * authority — guard_profile_update(), profiles_validate_hierarchy() and RLS — and
 * audits every change. Your own account: name only (nobody changes their own role,
 * approver or status, so the last administrator cannot lock everyone out).
 */
export async function updatePerson(formData: FormData) {
  const { supabase, profile } = await requireAdmin()
  const path = returnPath(formData)
  const id = text(formData, 'id')
  if (!UUID_RE.test(id)) back(path, 'error', 'Invalid request.')

  let patch: Record<string, unknown>
  if (id === profile.id) {
    const full_name = bounded(formData, 'full_name', 'The name', 120, path)
    if (!full_name) back(path, 'error', 'A name is required.')
    patch = { full_name }
  } else {
    if (id === text(formData, 'manager_id')) back(path, 'error', 'Nobody can be their own approver.')
    patch = { ...readAccount(formData, path), active: formData.get('active') === 'on' }
    // ADM-02: a role change or deactivation that affects reports, projects or open requests
    // needs an explicit confirmation from the administrator (shown in the form).
    const { data: cur } = await supabase.from('profiles').select('role, active').eq('id', id).maybeSingle()
    const current = cur as { role: string; active: boolean } | null
    if (current && (current.role !== patch.role || (current.active && !patch.active)) && formData.get('confirm_impact') !== 'on') {
      const { data: imp, error: impErr } = await supabase.rpc('admin_account_impacts')
      if (impErr) back(path, 'error', `The effect of this change could not be checked (${impErr.message}). Nothing was saved.`)
      const row = ((imp ?? []) as { profile_id: string; direct_reports: number; owned_active_projects: number; own_open_requests: number }[]).find((r) => r.profile_id === id)
      if (row && (row.direct_reports > 0 || row.owned_active_projects > 0)) {
        back(path, 'error', `Nothing was saved. This person has ${row.direct_reports} direct report(s) and manages ${row.owned_active_projects} active project(s). Read the warning in the form, tick the confirmation and save again.`)
      }
    }
  }

  const { data, error } = await supabase.from('profiles').update(patch).eq('id', id).select('id')
  if (error) back(path, 'error', error.message)
  if (!data?.length) back(path, 'error', 'Nothing was changed. Only an active System Administrator can change accounts.')
  revalidatePath('/', 'layout')
  back(path, 'ok', 'Account updated.')
}

/** Reporting Hierarchy: change one person's assigned approver. */
export async function assignApprover(formData: FormData) {
  const { supabase } = await requireAdmin()
  const path = returnPath(formData, '/people/hierarchy')
  const id = text(formData, 'id')
  const managerId = text(formData, 'manager_id')
  if (!UUID_RE.test(id) || (managerId && !UUID_RE.test(managerId))) back(path, 'error', 'Invalid request.')
  if (managerId === id) back(path, 'error', 'Nobody can be their own approver.')
  const { data, error } = await supabase.from('profiles').update({ manager_id: managerId || null }).eq('id', id).select('id')
  if (error) back(path, 'error', error.message)
  if (!data?.length) back(path, 'error', 'Nothing was changed.')
  revalidatePath('/', 'layout')
  back(path, 'ok', managerId ? 'Approver assigned. Any waiting requests moved to the new approver.' : 'Approver removed.')
}

/**
 * Create a user account (System Administrator only).
 *  1. requireAdmin() re-checks in the database that the caller is an ACTIVE admin.
 *  2. The Supabase Auth account is created server-side with the privileged Auth
 *     client (service-role key, server-only). The database trigger creates the
 *     linked profile as an ordinary Employee — sign-up metadata never sets a role.
 *  3. Role, approver and details are then set with the ADMINISTRATOR'S OWN session,
 *     so RLS, the hierarchy validation and the audit trail all apply.
 *  4. If step 3 fails, the just-created Auth account is removed again, so no
 *     half-configured account is left behind.
 * The initial password goes straight to Supabase Auth; it is never stored or logged.
 */
export async function createUser(formData: FormData) {
  const { supabase } = await requireAdmin()
  const path = returnPath(formData)
  const authAdmin = createAuthAdmin()
  if (!authAdmin) {
    back(path, 'error', 'Account creation is not configured on this server (SUPABASE_SERVICE_ROLE_KEY is not set). Create the account in Supabase → Authentication → Users, then set its role here.')
  }

  const email = text(formData, 'email').toLowerCase()
  if (!EMAIL_RE.test(email) || email.length > 254) back(path, 'error', 'Enter a valid email address.')
  const password = String(formData.get('password') ?? '')
  if (password.length < 12 || password.length > 128) back(path, 'error', 'The initial password must be 12–128 characters.')
  const account = readAccount(formData, path)

  // ADM-03: exact, case-insensitive match (no LIKE wildcards), across profiles AND Auth users
  const { data: inUse, error: inUseErr } = await supabase.rpc('admin_email_in_use', { p_email: email })
  if (inUseErr) back(path, 'error', `The email address could not be checked (${inUseErr.message}). Nothing was created.`)
  if (inUse) back(path, 'error', 'An account with this email already exists.')

  const { data: created, error: createErr } = await authAdmin.createUser({
    email,
    password,
    email_confirm: true,
    user_metadata: { full_name: account.full_name },
  })
  if (createErr || !created?.user) {
    const msg = createErr?.message ?? 'unknown error'
    back(path, 'error', /database error/i.test(msg)
      ? 'Supabase refused the account. If sign-ups are limited to one email domain (System Settings), use an address in that domain.'
      : `The account could not be created: ${msg}`)
  }
  const uid = created.user.id

  const { data: rows, error: upErr } = await supabase.from('profiles').update(account).eq('id', uid).select('id')
  if (upErr || !rows?.length) {
    const { error: delErr } = await authAdmin.deleteUser(uid)
    back(path, 'error', delErr
      ? `The account was created but its role could not be set (${upErr?.message ?? 'not allowed'}). It exists as an Employee with no approver — find ${email} below and correct it.`
      : `The account could not be set up (${upErr?.message ?? 'not allowed'}). It was removed again; nothing was kept.`)
  }
  // ADM-05: the audit entry is part of the result; a failure is reported, never hidden
  const { error: auditErr } = await supabase.rpc('admin_record_account_created', { p_profile: uid, p_method: 'created with an initial password' })
  revalidatePath('/', 'layout')
  if (auditErr) {
    back(path, 'error', `The account for ${email} was created and configured, but the "account created" audit entry could not be written (${auditErr.message}). The role and approver changes were audited by the database. Record the creation manually if your policy requires it.`)
  }
  back(path, 'ok', `Account created for ${email}. Share the initial password securely.`)
}
