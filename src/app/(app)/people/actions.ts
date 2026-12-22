'use server'

import { nudgeQueuedPlans } from '@/lib/projects/project-replan-nudge'
import { revalidatePath } from 'next/cache'
import { requireAdmin } from '@/lib/access/auth'
import { back } from '@/lib/shared/flash'
import { UUID_RE } from '@/lib/reports/approval-records'
import { adminAuthMessage, adminDiagnostics, authErrorMessage, createAuthAdmin, logAdminFailure, probeAdminAuth } from '@/lib/supabase/admin'
import { classifyAuthError } from '@/lib/supabase/admin-config'
import { isAppRole, routeForRole, type AppRole } from '@/lib/shared/types'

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
  nudgeQueuedPlans()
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

/** Same rule as the form: 12–128 characters. Supabase Auth may add its own policy on top. */
const PASSWORD_MIN = 12
const PASSWORD_MAX = 128

/**
 * Create a user account entirely in the app (System Administrator only, update 0012).
 *  1. requireAdmin(): signed in AND an active System Administrator in the database.
 *  2. Configuration: a valid privileged key for THIS project (names/kinds only are reported).
 *  3. Every field is validated; the approver must be an active person with the role the
 *     new account's role reports to; the email must be unused (profiles AND Auth users).
 *  4. The Supabase Auth account is created server-side with auth.admin.createUser()
 *     (email confirmed, metadata = name only). The existing database trigger creates
 *     the linked profile as an ordinary Employee; no second profile is written.
 *  5. Role, approver, details, time tracking and status are set with the
 *     ADMINISTRATOR'S OWN session (RLS, hierarchy validation and audit apply), then read
 *     back and compared. The administrator's session is never touched.
 *  6. If step 5 fails, ONLY the Auth account created in step 4 is removed again, so no
 *     half-configured account remains. Existing accounts are never deleted or changed.
 *  7. The creation is audited; success is reported only when every step succeeded.
 * The initial password goes straight to Supabase Auth; it is never stored or logged.
 */
export async function createUser(formData: FormData) {
  const { supabase, profile } = await requireAdmin()
  const path = returnPath(formData, '/people?create=1')

  const diag = adminDiagnostics()
  if (diag.status !== 'ok') back(path, 'error', adminAuthMessage())
  const authAdmin = createAuthAdmin()
  if (!authAdmin) back(path, 'error', adminAuthMessage())

  const email = text(formData, 'email').toLowerCase()
  if (!email) back(path, 'error', 'Enter the email address the person will sign in with. Nothing was created.')
  if (!EMAIL_RE.test(email) || email.length > 254) back(path, 'error', 'Enter a valid email address (for example name@company.com). Nothing was created.')
  const password = String(formData.get('password') ?? '')
  if (password.length < PASSWORD_MIN || password.length > PASSWORD_MAX) back(path, 'error', `The initial password must be ${PASSWORD_MIN}–${PASSWORD_MAX} characters (${password.length} entered). Nothing was created.`)
  const account = readAccount(formData, path)
  // Account status (policy POL-02: an account may be active without an approver; it then cannot submit)
  const active = formData.get('active') === 'on'

  // Approver: validated BEFORE anything is created (the database re-checks on save)
  const route = routeForRole(account.role)
  if (route && account.manager_id) {
    const { data: ap, error: apErr } = await supabase.from('profiles').select('id, role, active, full_name').eq('id', account.manager_id).maybeSingle()
    if (apErr) back(path, 'error', `The approver could not be checked (${apErr.message}). Nothing was created.`)
    const a = ap as { role: AppRole; active: boolean; full_name: string } | null
    if (!a) back(path, 'error', 'The selected approver does not exist. Reload the page and choose again. Nothing was created.')
    if (!a.active) back(path, 'error', `The selected approver (${a.full_name}) is inactive. Choose an active person. Nothing was created.`)
    if (a.role !== route) back(path, 'error', `The selected approver (${a.full_name}) cannot approve this role. Choose a person with the required approver role. Nothing was created.`)
  }

  // ADM-03: exact, case-insensitive match (no LIKE wildcards), across profiles AND Auth users
  const { data: inUse, error: inUseErr } = await supabase.rpc('admin_email_in_use', { p_email: email })
  if (inUseErr) back(path, 'error', `The email address could not be checked (${inUseErr.message}). Nothing was created.`)
  if (inUse) back(path, 'error', `An account with ${email} already exists. Find it in the list below instead of creating a new one. Nothing was created.`)

  // Create the Auth account. Errors are classified outside the try block so the
  // redirect thrown by back() is never caught here.
  let created: Awaited<ReturnType<typeof authAdmin.createUser>> | null = null
  let thrown: Error | null = null
  try {
    created = await authAdmin.createUser({
      email,
      password,
      email_confirm: true,
      user_metadata: { full_name: account.full_name },
    })
  } catch (e) {
    thrown = e instanceof Error ? e : new Error(String(e))
  }
  if (thrown) {
    const category = classifyAuthError({ message: thrown.message, name: thrown.name })
    logAdminFailure('create', category, thrown)
    back(path, 'error', authErrorMessage(category, thrown.message))
  }
  if (!created || created.error || !created.data?.user) {
    const createErr = created?.error ?? null
    const category = classifyAuthError(createErr)
    logAdminFailure('create', category, createErr ?? 'no user returned')
    back(path, 'error', authErrorMessage(category, createErr?.message))
  }
  const uid = created.data.user.id

  // Compensation: remove ONLY the Auth account created above (never an existing one).
  async function undo(reason: string): Promise<never> {
    const { error: delErr } = await authAdmin!.deleteUser(uid)
    if (delErr) {
      logAdminFailure('undo', classifyAuthError(delErr), delErr)
      back(path, 'error', `The account for ${email} was created in Supabase Authentication but could not be fully configured (${reason}), and it could not be removed automatically. It is listed below as an Employee: correct its role, approver and status, or deactivate it.`)
    }
    back(path, 'error', `The account could not be configured (${reason}). The new sign-in was removed again; nothing was kept and no existing account was changed.`)
  }

  const patch = { ...account, active }
  const { data: rows, error: upErr } = await supabase.from('profiles').update(patch).eq('id', uid).select('id, role, manager_id, active, tracks_time')
  if (upErr) {
    logAdminFailure('configure', 'database', upErr)
    await undo(/approver|role|CEO|admin/i.test(upErr.message) ? upErr.message : `database error: ${upErr.message}`)
  }
  const saved = (rows ?? [])[0] as { role: AppRole; manager_id: string | null; active: boolean; tracks_time: boolean } | undefined
  if (!saved) {
    logAdminFailure('configure', 'no_profile_row', 'profile not found or not updatable after sign-up')
    await undo('the profile for the new sign-in was not found or could not be updated')
  }
  if (saved!.role !== patch.role || (saved!.manager_id ?? null) !== (patch.manager_id ?? null) || saved!.active !== patch.active || saved!.tracks_time !== patch.tracks_time) {
    logAdminFailure('configure', 'verify_mismatch', 'saved profile differs from the requested configuration')
    await undo('the saved role, approver or status did not match what was requested')
  }

  // ADM-05: the audit entry is part of the result; a failure is reported, never hidden
  const { error: auditErr } = await supabase.rpc('admin_record_account_created', { p_profile: uid, p_method: `created in the app by ${profile.full_name}` })
  revalidatePath('/', 'layout')
  if (auditErr) {
    logAdminFailure('audit', 'database', auditErr)
    back('/people', 'error', `The account for ${email} was created and configured, but the "account created" audit entry could not be written (${auditErr.message}). The role and approver changes were audited by the database. Record the creation manually if your policy requires it.`)
  }
  const approverNote = route ? (patch.manager_id ? 'with an approver' : 'without an approver (they can sign in but cannot submit requests until one is assigned)') : ''
  back('/people', 'ok', `Account created for ${email}${approverNote ? ` ${approverNote}` : ''}; status ${active ? 'active — they can sign in now' : 'inactive — they cannot sign in until activated'}. Share the initial password securely.`)
}

/** Live check of the account-creation setup (System Administrator only). Changes nothing. */
export async function testAccountCreationSetup() {
  await requireAdmin()
  const r = await probeAdminAuth()
  back('/people?setup=1', r.ok ? 'ok' : 'error', r.message)
}
