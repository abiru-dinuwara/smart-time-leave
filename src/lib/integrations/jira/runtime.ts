import 'server-only'
// Binds the Jira logic to this server's environment and Supabase (update 0020).
import { createClient } from '@supabase/supabase-js'
import { getSupabaseConfig } from '@/lib/supabase/config'
import { selectKey } from '@/lib/supabase/admin-config'
import { parseKey } from '../crypto'
import { jiraConfigStatus } from './config'
import { JiraError } from './errors'
import { PROVIDER_JIRA, type ConnectionInfo, type Deps, type Store, type SyncCounts, type TokenRow } from './service'
import type { JiraItem } from './jira-api'
import type { JiraSite } from './oauth'
import type { PrivacyStore } from './privacy'

const P = PROVIDER_JIRA

/** The service-role database client, used ONLY for the server-side functions of 0019 / 0020 below (never for user data). */
function serviceStore(): Store | null {
  const config = getSupabaseConfig()
  const selected = selectKey(process.env)
  if (!config || !selected) return null
  const db = createClient(config.url, selected.key, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    global: { headers: { 'X-Client-Info': 'smart-time-leave-jira' } },
  })
  // Messages from the database are logged without values; only the function name is exposed to callers.
  const call = async <T,>(fn: string, args: Record<string, unknown>): Promise<T> => {
    const { data, error } = await db.rpc(fn, args)
    if (error) {
      console.error(`[jira] database function ${fn} failed (${error.code ?? 'error'})`)
      if (error.message.includes('SUGGESTION_CONNECTION_CHANGED')) throw new JiraError('connection_changed', 'connection changed')
      if (['PGRST202', 'PGRST204', '42883', '42P01', '42703'].includes(error.code)) throw new JiraError('database', 'database update required')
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
      return call<string>('integration_connection_save', {
        p_user: a.user, p_provider: P, p_email: a.email, p_subject: a.accountId, p_scopes: a.scopes,
        p_access_enc: a.accessEnc, p_refresh_enc: a.refreshEnc, p_expires: a.expires.toISOString(), p_sites: a.sites,
      })
    },
    async connectionInfo(user): Promise<ConnectionInfo | null> {
      const { data, error } = await db.from('calendar_connections')
        .select('external_account_id, site_id, site_name, sites, last_synced_at').eq('user_id', user).eq('provider', P).maybeSingle()
      if (error) { console.error(`[jira] reading the connection failed (${error.code ?? 'error'})`); throw new Error('reading the connection failed') }
      if (!data || !data.external_account_id) return null
      const sites = Array.isArray(data.sites) ? (data.sites as { id?: string; name?: string; url?: string }[]).filter((s) => s.id).map((s) => ({ id: String(s.id), name: s.name ?? '', url: s.url ?? '' }) as JiraSite) : []
      return { accountId: data.external_account_id as string, siteId: (data.site_id as string | null) ?? null, siteName: (data.site_name as string | null) ?? null, sites, lastSyncedAt: data.last_synced_at ? new Date(data.last_synced_at as string) : null }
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
      return (await call<boolean>('integration_connection_remove', { p_user: user, p_provider: P })) === true
    },
    async syncSuggestions(user, site, date, items: JiraItem[]) {
      return call<SyncCounts>('sync_jira_suggestions', { p_user: user, p_site: site, p_date: date, p_items: items })
    },
  }
}

export type DepsResult = { ok: true; deps: Deps } | { ok: false; missing: string[]; problem?: string }

/** Everything the integration needs, or exactly what is missing (names only, never values). */
export function jiraDeps(): DepsResult {
  const status = jiraConfigStatus(process.env)
  if (!status.ok) return status
  const store = serviceStore()
  if (!store) return { ok: false, missing: ['SUPABASE_SERVICE_ROLE_KEY'] }
  return { ok: true, deps: { store, cfg: status.config, key: parseKey(process.env.INTEGRATION_TOKEN_ENCRYPTION_KEY), fetch, now: () => new Date() } }
}

export const jiraConfigured = () => jiraConfigStatus(process.env).ok

/** Disconnecting must work even if the Jira settings were removed later: it needs only the database store. */
export function disconnectDeps(): DepsResult {
  const full = jiraDeps()
  if (full.ok) return full
  const store = serviceStore()
  let key: Buffer
  try { key = parseKey(process.env.INTEGRATION_TOKEN_ENCRYPTION_KEY) } catch { return full }
  if (!store) return full
  return { ok: true, deps: { store, cfg: { clientId: '', clientSecret: '', redirectUri: '' }, key, fetch, now: () => new Date() } }
}

/** Database side of the weekly Atlassian personal data report (update 0021). Service role, server functions only. */
export function privacyStore(): PrivacyStore | null {
  const config = getSupabaseConfig()
  const selected = selectKey(process.env)
  if (!config || !selected) return null
  const db = createClient(config.url, selected.key, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    global: { headers: { 'X-Client-Info': 'smart-time-leave-jira-privacy' } },
  })
  const call = async <T,>(fn: string, args: Record<string, unknown>): Promise<T> => {
    const { data, error } = await db.rpc(fn, args)
    if (error) {
      console.error(`[jira-privacy] database function ${fn} failed (${error.code ?? 'error'})`)
      throw new Error(`database function ${fn} failed`)
    }
    return data as T
  }
  return {
    async listAccounts() {
      const rows = await call<{ user_id: string; account_id: string; refreshed_at: string }[]>('jira_privacy_accounts', {})
      return (rows ?? []).map((r) => ({ userId: r.user_id, accountId: r.account_id, refreshedAt: new Date(r.refreshed_at) }))
    },
    async erase(userId) { return (await call<boolean>('integration_connection_remove', { p_user: userId, p_provider: P })) === true },
    async refreshed(userId, email) { return (await call<boolean>('jira_personal_data_refreshed', { p_user: userId, p_email: email })) === true },
    async audit(action, detail) { await call('jira_privacy_audit', { p_action: action, p_detail: detail }) },
  }
}
