import { createClient } from '@supabase/supabase-js'
import { getSupabaseConfig } from './config'

/**
 * SERVER-ONLY privileged Supabase Auth client (update 0010).
 *
 * Used for exactly one thing: creating a Supabase Authentication account when an
 * active System Administrator adds a user in People Management. It deliberately
 * returns ONLY `auth.admin` — never a database client — so the service-role key can
 * never be used for timesheets, leave, approvals or any other table access. All
 * profile changes (role, approver, details) are made afterwards with the signed-in
 * administrator's own session, under row-level security and the database triggers.
 *
 * The key is read from SUPABASE_SERVICE_ROLE_KEY (or SUPABASE_SECRET_KEY). It has no
 * NEXT_PUBLIC_ prefix, so Next.js never bundles it into browser code. Import this
 * module only from Server Actions / server components.
 */

function rawServiceKey(): string {
  return (process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SUPABASE_SECRET_KEY || '').trim()
}

function isServiceKey(key: string): boolean {
  if (key.startsWith('sb_secret_')) return true
  if (key.startsWith('sb_publishable_')) return false
  try {
    const payload = JSON.parse(Buffer.from(key.split('.')[1] ?? '', 'base64url').toString())
    return payload.role === 'service_role'
  } catch {
    return false
  }
}

function readServiceKey(): string | null {
  const key = rawServiceKey()
  return key && isServiceKey(key) ? key : null
}

/**
 * Why in-app account creation is (not) available — never the key itself (STLA-104/108,
 * update 0012). 'missing': no server-only key is set; 'invalid': a value is set but it is
 * not a secret / service-role key (for example the publishable key was pasted);
 * 'no_public_config': the public Supabase URL / key are not configured.
 */
export type AdminAuthStatus = 'ok' | 'missing' | 'invalid' | 'no_public_config'
export function adminAuthStatus(): AdminAuthStatus {
  if (typeof window !== 'undefined') return 'missing'
  if (!getSupabaseConfig()) return 'no_public_config'
  const key = rawServiceKey()
  if (!key) return 'missing'
  return isServiceKey(key) ? 'ok' : 'invalid'
}

/** What to tell the System Administrator when account creation is unavailable. Contains no secret. */
export function adminAuthMessage(status: AdminAuthStatus): string {
  switch (status) {
    case 'invalid':
      return 'Account creation is not available: the server-only key in SUPABASE_SERVICE_ROLE_KEY (or SUPABASE_SECRET_KEY) is not a Supabase secret / service-role key — it may be the publishable key. The deployment owner must set the secret key from Supabase → Project Settings → API keys and redeploy.'
    case 'no_public_config':
      return 'Account creation is not available: the Supabase URL and publishable key are not configured on this server.'
    case 'missing':
      return 'Account creation is not configured on this server (no server-only SUPABASE_SERVICE_ROLE_KEY is set). The deployment owner can add it and redeploy; until then, create the account in Supabase → Authentication → Users, then set its role here.'
    default:
      return ''
  }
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
  if (typeof window !== 'undefined') throw new Error('The privileged Supabase client is server-only.')
  const config = getSupabaseConfig()
  const key = readServiceKey()
  if (!config || !key) return null
  const client = createClient(config.url, key, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  })
  return client.auth.admin
}
