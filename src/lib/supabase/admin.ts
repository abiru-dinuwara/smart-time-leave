import 'server-only'
import { createClient } from '@supabase/supabase-js'
import { getSupabaseConfig } from './config'
import {
  classifyAuthError,
  diagnose,
  scrub,
  selectKey,
  statusMessage,
  type AdminAuthStatus,
  type AdminDiagnostics,
  type AuthErrorCategory,
} from './admin-config'

/**
 * SERVER-ONLY privileged Supabase Auth client (update 0010, hardened in update 0012).
 *
 * Used for exactly one thing: creating a Supabase Authentication account when an
 * active System Administrator adds a user in People Management. It returns ONLY
 * `auth.admin`, never a database client, so the privileged key cannot be used for
 * timesheets, leave, approvals or any other table. Profile changes (role, approver,
 * status) are made afterwards with the signed-in administrator's own session, under
 * row-level security and the database triggers.
 *
 * `import 'server-only'` makes the build fail if this module is ever imported into
 * browser code. The client is created with its own key, no cookies, no stored
 * session and no token refresh, so it is completely separate from the signed-in
 * user's session and can never replace the administrator's session.
 *
 * Key variables and precedence: see admin-config.ts (SUPABASE_SERVICE_ROLE_KEY, then
 * SUPABASE_SECRET_KEY). Values are never logged, returned or shown.
 */

export type { AdminAuthStatus, AdminDiagnostics, AuthErrorCategory }

/** What this running deployment sees (names and facts only). */
export function adminDiagnostics(): AdminDiagnostics {
  const config = getSupabaseConfig()
  return diagnose(process.env, Boolean(config), config?.url)
}

export function adminAuthStatus(): AdminAuthStatus {
  return adminDiagnostics().status
}

export function adminAuthMessage(status?: AdminAuthStatus): string {
  const d = adminDiagnostics()
  return status && status !== d.status ? statusMessage({ ...d, status }) : statusMessage(d)
}

/** True when in-app account creation is configured on this server. */
export function adminAuthConfigured(): boolean {
  return adminAuthStatus() === 'ok'
}

/**
 * The privileged Auth admin API, or null when not configured. Callers MUST have
 * verified (with requireAdmin) that the signed-in user is an active System
 * Administrator before calling this.
 */
export function createAuthAdmin() {
  if (adminAuthStatus() !== 'ok') return null
  const config = getSupabaseConfig()
  const selected = selectKey(process.env)
  if (!config || !selected) return null
  const client = createClient(config.url, selected.key, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    global: { headers: { 'X-Client-Info': 'smart-time-leave-admin' } },
  })
  return client.auth.admin
}

export interface ProbeResult {
  ok: boolean
  category: 'ok' | 'not_configured' | AuthErrorCategory
  message: string
}

/**
 * Live check that the key is accepted by THIS project's Supabase Auth (reads one
 * user id page; changes nothing). Distinguishes "configured" from "actually works".
 */
export async function probeAdminAuth(): Promise<ProbeResult> {
  const d = adminDiagnostics()
  if (d.status !== 'ok') return { ok: false, category: 'not_configured', message: statusMessage(d) }
  const admin = createAuthAdmin()
  if (!admin) return { ok: false, category: 'not_configured', message: statusMessage(d) }
  try {
    const { error } = await admin.listUsers({ page: 1, perPage: 1 })
    if (!error) return { ok: true, category: 'ok', message: `Supabase Authentication accepted the key from ${d.source}. Account creation is ready.` }
    const category = classifyAuthError(error)
    logAdminFailure('probe', category, error)
    return { ok: false, category, message: authErrorMessage(category, error.message) }
  } catch (e) {
    const err = e as Error
    const category = classifyAuthError({ message: err.message, name: err.name })
    logAdminFailure('probe', category, err)
    return { ok: false, category, message: authErrorMessage(category, err.message) }
  }
}

/** A safe, specific explanation for a Supabase Auth admin failure. */
export function authErrorMessage(category: AuthErrorCategory | 'not_configured', raw?: string): string {
  switch (category) {
    case 'duplicate':
      return 'An account with this email already exists in Supabase Authentication. Nothing was created.'
    case 'weak_password':
      return 'Supabase Authentication refused the password under its password policy (length or strength). Choose a stronger initial password. Nothing was created.'
    case 'invalid_email':
      return 'Supabase Authentication refused the email address. Check it and try again. Nothing was created.'
    case 'invalid_credentials':
      return 'Supabase Authentication rejected the server key (invalid, revoked, or from a different project). The deployment owner must set the secret key of THIS project in SUPABASE_SERVICE_ROLE_KEY and redeploy. Nothing was created.'
    case 'database_refused':
      return 'Supabase refused to create the profile for this account. If System Settings limits sign-ups to one email domain, use an address in that domain. Nothing was created.'
    case 'rate_limited':
      return 'Supabase Authentication is rate-limiting requests. Wait a minute and try again. Nothing was created.'
    case 'unreachable':
      return 'The server could not reach Supabase Authentication (network error). Try again; if it persists, check NEXT_PUBLIC_SUPABASE_URL. Nothing was created.'
    case 'not_configured':
      return adminAuthMessage()
    default:
      return `Supabase Authentication returned an error: ${scrub(raw ?? 'unknown error')}. Nothing was created.`
  }
}

/** Server log line for the deployment owner: category and safe text only, never keys or passwords. */
export function logAdminFailure(step: string, category: string, err: unknown) {
  const msg = err instanceof Error ? err.message : typeof err === 'object' && err && 'message' in err ? String((err as { message: unknown }).message) : String(err)
  console.error(`[account-creation] step=${step} category=${category} message=${scrub(msg)}`)
}
