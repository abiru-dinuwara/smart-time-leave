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

/** Details + role + approver from the person form. Approver only when the role needs one. */
function readAccount(f: FormData, path: string) {
  const full_name = text(f, 'full_name').slice(0, 120)
  if (!full_name) back(path, 'error', 'A name is required.')
  const roleRaw = text(f, 'role')
  if (!isAppRole(roleRaw)) back(path, 'error', 'Choose one of the eight roles.')
  const role = roleRaw as AppRole
  const route = routeForRole(role)
  const managerRaw = text(f, 'manager_id')
  if (managerRaw && !UUID_RE.test(managerRaw)) back(path, 'error', 'Invalid approver.')
  return {
    full_name,
    emp_no: text(f, 'emp_no').slice(0, 40) || null,
    department: text(f, 'department').slice(0, 120) || null,
    team: text(f, 'team').slice(0, 120) || null,
    position: text(f, 'position').slice(0, 120) || null,
    role,
    // CEO and System Administrator have no approver and never track time
    manager_id: route ? managerRaw || null : null,
    tracks_time: route ? f.get('tracks_time') === 'on' : false,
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
    const full_name = text(formData, 'full_name').slice(0, 120)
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

  const { data: existing } = await supabase.from('profiles').select('id').ilike('email', email).limit(1)
  if (existing?.length) back(path, 'error', 'An account with this email already exists.')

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
  await supabase.rpc('admin_record_account_created', { p_profile: uid, p_method: 'created with an initial password' })
  revalidatePath('/', 'layout')
  back(path, 'ok', `Account created for ${email}. Share the initial password securely.`)
}
