import 'server-only'
// Binds the Google Calendar logic to this server's environment and Supabase (update 0019).
import { createClient } from '@supabase/supabase-js'
import { getSupabaseConfig } from '@/lib/supabase/config'
import { selectKey } from '@/lib/supabase/admin-config'
import { parseKey } from '../crypto'
import { googleConfigStatus } from './config'
import { GoogleError } from './errors'
import type { Deps, Store, SuggestionItem, SyncCounts, TokenRow } from './service'
import { PROVIDER_GOOGLE_CALENDAR } from '../types'
import { runLeaveCalendarJobs, type LeaveCalendarStore } from './leave-calendar'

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
      if (error.message.includes('SUGGESTION_CONNECTION_CHANGED')) throw new GoogleError('connection_changed', 'connection changed')
      if (['PGRST202', 'PGRST204', '42883', '42P01', '42703'].includes(error.code)) throw new GoogleError('database', 'database update required')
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
    async writeGrantSet(user, granted, enable) {
      // A read-only legacy connection can still work without 0022, but never report
      // successful leave sync unless the write grant and queue were actually saved.
      try {
        const saved = await call<boolean>('calendar_leave_write_set', { p_user: user, p_provider: P, p_granted: granted, p_enable: enable })
        if (!saved) throw new Error('Google Calendar connection was not found')
      } catch (error) {
        if (granted || enable) throw error
      }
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

// ------------------------------------------------- approved leave -> the employee's own calendar (0022)

/** The outbox side of the leave calendar sync: service role, server-side functions only. */
export function leaveCalendarStore(): LeaveCalendarStore | null {
  const config = getSupabaseConfig()
  const selected = selectKey(process.env)
  if (!config || !selected) return null
  const db = createClient(config.url, selected.key, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    global: { headers: { 'X-Client-Info': 'smart-time-leave-leave-calendar' } },
  })
  const call = async <T,>(fn: string, args: Record<string, unknown>): Promise<T> => {
    const { data, error } = await db.rpc(fn, args)
    if (error) {
      console.error(`[leave-calendar] database function ${fn} failed (${error.code ?? 'error'})`)
      throw new Error(`database function ${fn} failed`)
    }
    return data as T
  }
  return {
    async claim(limit, userId) {
      const rows = await call<{
        id: string; user_id: string; leave_request_id: string; work_date: string; leave_session: 'full' | 'AM' | 'PM'
        all_day: boolean; start_min: number | null; end_min: number | null; desired_state: 'present' | 'absent'
        google_event_id: string | null; attempts: number; time_zone: string | null
      }[]>('leave_calendar_claim', { p_limit: limit, p_user: userId })
      return (rows ?? []).map((r) => ({
        id: r.id, userId: r.user_id, leaveRequestId: r.leave_request_id, workDate: r.work_date,
        leaveSession: r.leave_session, allDay: r.all_day, startMin: r.start_min, endMin: r.end_min,
        timeZone: r.time_zone || 'UTC', desiredState: r.desired_state, googleEventId: r.google_event_id, attempts: r.attempts,
      }))
    },
    async complete(a) {
      return call<string>('leave_calendar_complete', {
        p_id: a.id, p_ok: a.ok, p_event_id: a.eventId ?? null, p_error: a.error ?? null,
        p_retryable: a.retryable ?? true, p_reconnect: a.reconnect ?? false,
      })
    },
    async clearWritePermission(userId) {
      await call('calendar_leave_write_set', { p_user: userId, p_provider: P, p_granted: false, p_enable: false })
    },
  }
}

/**
 * Run the due leave-calendar work. Never throws: a Google or database problem must not disturb the
 * approval, the cancellation or the page that triggered it.
 */
export async function runLeaveCalendarSync(o: { userId?: string | null; limit?: number; appUrl?: string } = {}) {
  const d = googleDeps()
  const store = leaveCalendarStore()
  if (!d.ok || !store) return null
  try {
    return await runLeaveCalendarJobs(d.deps, store, o)
  } catch {
    console.error('[leave-calendar] run failed')
    return null
  }
}
