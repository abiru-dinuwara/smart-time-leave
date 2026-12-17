import 'server-only'
// Binds the Google Calendar logic to this server's environment and Supabase (update 0019).
import { createClient } from '@supabase/supabase-js'
import { getSupabaseConfig } from '@/lib/supabase/config'
import { selectKey } from '@/lib/supabase/admin-config'
import { parseKey } from '../crypto'
import { googleConfigStatus } from './config'
import type { Deps, Store, SuggestionItem, SyncCounts, TokenRow } from './service'
import { PROVIDER_GOOGLE_CALENDAR } from '../types'

const P = PROVIDER_GOOGLE_CALENDAR

/** The service-role database client, used ONLY for the 0019 server-side functions below (never for user data). */
function serviceStore(): Store | null {
  const config = getSupabaseConfig()
  const selected = selectKey(process.env)
  if (!config || !selected) return null
  const db = createClient(config.url, selected.key, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    global: { headers: { 'X-Client-Info': 'smart-time-leave-calendar' } },
  })
  // Messages from the database are logged without values; only the function name is exposed to callers.
  const call = async <T,>(fn: string, args: Record<string, unknown>): Promise<T> => {
    const { data, error } = await db.rpc(fn, args)
    if (error) {
      console.error(`[google-calendar] database function ${fn} failed (${error.code ?? 'error'})`)
      throw new Error(`database function ${fn} failed`)
    }
    return data as T
  }
  return {
    async oauthBegin(user, stateHash, verifierEnc, ttl) {
      await call('calendar_oauth_begin', { p_user: user, p_provider: P, p_state_hash: stateHash, p_verifier_enc: verifierEnc, p_ttl_seconds: ttl })
    },
    async oauthConsume(user, stateHash) {
      return (await call<string | null>('calendar_oauth_consume', { p_user: user, p_provider: P, p_state_hash: stateHash })) ?? null
    },
    async connectionSave(a) {
      return call<string>('calendar_connection_save', {
        p_user: a.user, p_provider: P, p_email: a.email, p_subject: a.subject, p_scopes: a.scopes,
        p_access_enc: a.accessEnc, p_refresh_enc: a.refreshEnc, p_expires: a.expires.toISOString(),
      })
    },
    async tokensGet(user) {
      const rows = await call<{ connection_id: string; account_email: string; connection_status: 'active' | 'needs_reconnect'; encrypted_access_token: string | null; encrypted_refresh_token: string | null; token_expires_at: string | null }[]>('calendar_tokens_get', { p_user: user, p_provider: P })
      const r = rows?.[0]
      if (!r) return null
      const row: TokenRow = {
        connectionId: r.connection_id, email: r.account_email, status: r.connection_status,
        encryptedAccess: r.encrypted_access_token, encryptedRefresh: r.encrypted_refresh_token,
        expiresAt: r.token_expires_at ? new Date(r.token_expires_at) : null,
      }
      return row
    },
    async tokensUpdate(user, accessEnc, expires, refreshEnc) {
      return (await call<boolean>('calendar_tokens_update', { p_user: user, p_provider: P, p_access_enc: accessEnc, p_expires: expires.toISOString(), p_refresh_enc: refreshEnc })) === true
    },
    async connectionMark(user, detail) {
      await call('calendar_connection_mark', { p_user: user, p_provider: P, p_detail: detail })
    },
    async connectionRemove(user) {
      return (await call<boolean>('calendar_connection_remove', { p_user: user, p_provider: P })) === true
    },
    async syncSuggestions(user, calendar, date, items: SuggestionItem[]) {
      return call<SyncCounts>('sync_timesheet_suggestions', { p_user: user, p_provider: P, p_calendar: calendar, p_date: date, p_items: items })
    },
  }
}

export type DepsResult = { ok: true; deps: Deps } | { ok: false; missing: string[]; problem?: string }

/** Everything the integration needs, or exactly what is missing (names only, never values). */
export function googleDeps(): DepsResult {
  const status = googleConfigStatus(process.env)
  if (!status.ok) return status
  const store = serviceStore()
  if (!store) return { ok: false, missing: ['SUPABASE_SERVICE_ROLE_KEY'] }
  return { ok: true, deps: { store, cfg: status.config, key: parseKey(process.env.INTEGRATION_TOKEN_ENCRYPTION_KEY), fetch, now: () => new Date() } }
}

export const googleConfigured = () => googleConfigStatus(process.env).ok

/**
 * Disconnecting must work even if the Google settings were removed later: it needs only the
 * database store and the encryption key (revoking at Google needs no client secret).
 */
export function disconnectDeps(): DepsResult {
  const full = googleDeps()
  if (full.ok) return full
  const store = serviceStore()
  let key: Buffer
  try { key = parseKey(process.env.INTEGRATION_TOKEN_ENCRYPTION_KEY) } catch { return full }
  if (!store) return full
  return { ok: true, deps: { store, cfg: { clientId: '', clientSecret: '', redirectUri: '' }, key, fetch, now: () => new Date() } }
}
