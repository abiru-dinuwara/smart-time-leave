// Google OAuth configuration (update 0019). Server-side only: never import this from a client component.
//
// One Google Cloud OAuth client serves the whole application; every employee connects their own
// Google account to it. All four values are secrets or secret-adjacent and are read ONLY from
// server environment variables (never NEXT_PUBLIC_).
import { encryptionConfigured } from '../crypto'

export const GOOGLE_CALLBACK_PATH = '/api/integrations/google-calendar/callback'
export const GOOGLE_AUTHORIZE_PATH = '/api/integrations/google-calendar/authorize'

/** The minimum Calendar permission (read-only events) plus the identity scopes needed to show which account is connected. */
export const GOOGLE_SCOPES = ['openid', 'email', 'https://www.googleapis.com/auth/calendar.events.readonly'] as const
export const CALENDAR_SCOPE = 'https://www.googleapis.com/auth/calendar.events.readonly'

/**
 * The extra permission for approved-leave synchronisation (update 0022). `calendar.events.owned` is the
 * NARROWEST Google scope that can create, change and delete events on a calendar the person owns — their
 * own primary calendar. It is asked for only when the employee switches the feature on, and it is added
 * to what they already granted (incremental authorisation), so read-only suggestions keep working for
 * everybody else.
 */
export const CALENDAR_WRITE_SCOPE = 'https://www.googleapis.com/auth/calendar.events.owned'
export const GOOGLE_SCOPES_WITH_WRITE = [...GOOGLE_SCOPES, CALENDAR_WRITE_SCOPE] as const

export interface GoogleConfig {
  clientId: string
  clientSecret: string
  redirectUri: string
}

export type Env = Record<string, string | undefined>

export type GoogleConfigStatus =
  | { ok: true; config: GoogleConfig }
  | { ok: false; missing: string[]; problem?: string }

/** Names only: never the values. */
export function googleConfigStatus(env: Env): GoogleConfigStatus {
  const get = (k: string) => env[k]?.trim() ?? ''
  const missing = ['GOOGLE_CLIENT_ID', 'GOOGLE_CLIENT_SECRET', 'GOOGLE_REDIRECT_URI'].filter((k) => !get(k))
  if (!encryptionConfigured(env.INTEGRATION_TOKEN_ENCRYPTION_KEY)) missing.push('INTEGRATION_TOKEN_ENCRYPTION_KEY')
  if (!env.SUPABASE_SERVICE_ROLE_KEY?.trim() && !env.SUPABASE_SECRET_KEY?.trim()) missing.push('SUPABASE_SERVICE_ROLE_KEY')
  if (missing.length) return { ok: false, missing }

  let uri: URL
  try {
    uri = new URL(get('GOOGLE_REDIRECT_URI'))
  } catch {
    return { ok: false, missing: [], problem: 'GOOGLE_REDIRECT_URI is not a valid address.' }
  }
  const local = uri.hostname === 'localhost' || uri.hostname === '127.0.0.1'
  if (uri.protocol !== 'https:' && !(local && uri.protocol === 'http:'))
    return { ok: false, missing: [], problem: 'GOOGLE_REDIRECT_URI must start with https:// (http:// is only allowed for localhost).' }
  if (uri.pathname !== GOOGLE_CALLBACK_PATH || uri.search || uri.hash)
    return { ok: false, missing: [], problem: `GOOGLE_REDIRECT_URI must end with ${GOOGLE_CALLBACK_PATH} and have no query string.` }
  return { ok: true, config: { clientId: get('GOOGLE_CLIENT_ID'), clientSecret: get('GOOGLE_CLIENT_SECRET'), redirectUri: uri.toString() } }
}
