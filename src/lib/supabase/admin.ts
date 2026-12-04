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

function readServiceKey(): string | null {
  const key = (process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SUPABASE_SECRET_KEY || '').trim()
  if (!key) return null
  if (key.startsWith('sb_secret_')) return key
  if (key.startsWith('sb_publishable_')) return null
  try {
    const payload = JSON.parse(Buffer.from(key.split('.')[1] ?? '', 'base64url').toString())
    return payload.role === 'service_role' ? key : null
  } catch {
    return null
  }
}

/** True when in-app account creation is configured on this server. */
export function adminAuthConfigured(): boolean {
  return typeof window === 'undefined' && Boolean(getSupabaseConfig() && readServiceKey())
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
