'use server'

import { revalidatePath } from 'next/cache'
import { requireAdmin } from '@/lib/auth'
import { back } from '@/lib/flash'
import { UUID_RE } from '@/lib/approval-records'
import { createAuthAdmin } from '@/lib/supabase/admin'
import { isAppRole, routeForRole, type AppRole } from '@/lib/types'

const text = (f: FormData, k: string) => String(f.get(k) ?? '').trim()
const EMAIL_RE = /^[^@\s]+@[^@\s]+\.[^@\s]+$/

/** Only return to a People Management page (never an arbitrary URL). */
function returnPath(f: FormData, fallback = '/people') {
  const p = text(f, 'return_to')
  return /^\/people(\/(roles|hierarchy))?(\?[\w=&%.+-]*)?$/.test(p) ? p : fallback
}

function limited(f: FormData, key: string, max: number, label: string, path: string) {
  const value = text(f, key)
  if (value.length > max) back(path, 'error', `${label} must be at most ${max} characters.`)
  return value
}

/** Details + role + approver from the person form. Approver only when the role needs one. */
function readAccount(f: FormData, path: string) {
  const full_name = limited(f, 'full_name', 120, 'Name', path)
  if (!full_name) back(path, 'error', 'A name is required.')
  const roleRaw = text(f, 'role')
  if (!isAppRole(roleRaw)) back(path, 'error', 'Choose one of the eight roles.')
  const role = roleRaw as AppRole
  const route = routeForRole(role)
  const tracking = text(f, 'tracks_time')
  if (route && tracking !== 'on' && tracking !== 'off') back(path, 'error', 'Choose whether time tracking is enabled.')
  const managerRaw = text(f, 'manager_id')
  if (managerRaw && !UUID_RE.test(managerRaw)) back(path, 'error', 'Invalid approver.')
  return {
    full_name,
    emp_no: limited(f, 'emp_no', 40, 'Employee number', path) || null,
    department: limited(f, 'department', 120, 'Department', path) || null,
    team: limited(f, 'team', 120, 'Team', path) || null,
    position: limited(f, 'position', 120, 'Position', path) || null,
    role,
    // CEO and System Administrator have no approver and never track time
    manager_id: route ? managerRaw || null : null,
    tracks_time: Boolean(route) && tracking === 'on',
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
    const full_name = limited(formData, 'full_name', 120, 'Name', path)
    if (!full_name) back(path, 'error', 'A name is required.')
    patch = { full_name }
  } else {
    if (id === text(formData, 'manager_id')) back(path, 'error', 'Nobody can be their own approver.')
    patch = { ...readAccount(formData, path), active: formData.get('active') === 'on' }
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
 *  4. An incomplete profile remains inactive and can be reviewed by the administrator.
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

  const { data: existing, error: lookupError } = await supabase.rpc('admin_account_email_exists', { p_email: email })
  if (lookupError) back(path, 'error', 'Email availability could not be checked. Try again.')
  if (existing) back(path, 'error', 'An account with this email already exists.')

  const { data: created, error: createErr } = await authAdmin.createUser({
    email,
    password,
    email_confirm: true,
    app_metadata: { stl_staged: true },
    user_metadata: { full_name: account.full_name },
  })
  if (createErr || !created?.user) {
    const msg = createErr?.message ?? 'unknown error'
    back(path, 'error', /database error/i.test(msg)
      ? 'Supabase refused the account. If sign-ups are limited to one email domain (System Settings), use an address in that domain.'
      : `The account could not be created: ${msg}`)
  }
  const uid = created.user.id

  const { error: finishError } = await supabase.rpc('admin_finish_account', { p_profile: uid, p_account: account })
  if (finishError) {
    revalidatePath('/people')
    back(path, 'error', `Account setup could not be confirmed for ${email}. Review its status in People Management before retrying. A failed configuration leaves the profile inactive.`)
  }
  revalidatePath('/', 'layout')
  back(path, 'ok', `Account created for ${email}. Share the initial password securely.`)
}
