// The Google Calendar connection and import logic (update 0019), written against a small Store
// interface and an injectable fetch, so the whole flow is tested without Google or a database.
// The real Store (supabase-store.ts) calls the service-role-only database functions of 0019.
import { timingSafeEqual } from 'node:crypto'
import { buildSuggestions, type ProjectRef } from '@/lib/suggestions/engine'
import { dayWindow } from '@/lib/suggestions/time'
import { ctx, decrypt, encrypt, sha256Hex } from '../crypto'
import { PROVIDER_GOOGLE_CALENDAR, type SkipCounts } from '../types'
import { listPrimaryEvents, normaliseEvents } from './calendar-api'
import type { GoogleConfig } from './config'
import { friendlyGoogleError, GoogleError, NEEDS_RECONNECT } from './errors'
import { buildAuthUrl, exchangeCode, fetchAccount, hasCalendarScope, hasCalendarWriteScope, newPkce, newState, refreshAccessToken, revokeToken, type Fetch } from './oauth'

const P = PROVIDER_GOOGLE_CALENDAR

export interface TokenRow {
  connectionId: string
  email: string
  status: 'active' | 'needs_reconnect'
  encryptedAccess: string | null
  encryptedRefresh: string | null
  expiresAt: Date | null
}

export interface SyncCounts { inserted: number; updated: number; withdrawn: number; recorded_changes: number; unchanged: number }

export interface SuggestionItem {
  external_id: string; title: string; project_id: string | null; candidates: string[]; task: string; description: string
  start_time: string; end_time: string; response: string | null; source_updated: string | null
}

export interface Store {
  oauthBegin(user: string, stateHash: string, verifierEnc: string, ttlSeconds: number): Promise<void>
  oauthConsume(user: string, stateHash: string): Promise<string | null>
  connectionSave(a: { user: string; email: string; subject: string; scopes: string; accessEnc: string; refreshEnc: string | null; expires: Date }): Promise<string>
  tokensGet(user: string): Promise<TokenRow | null>
  tokensUpdate(user: string, accessEnc: string, expires: Date, refreshEnc: string | null): Promise<boolean>
  connectionMark(user: string, detail: 'revoked' | 'expired' | 'missing_permission' | 'invalid'): Promise<void>
  connectionRemove(user: string): Promise<boolean>
  /** Record whether Google granted the leave-writing permission, and switch the feature on when asked. */
  writeGrantSet(user: string, granted: boolean, enable: boolean): Promise<void>
  syncSuggestions(user: string, calendar: string, date: string, items: SuggestionItem[]): Promise<SyncCounts>
}

export interface Deps {
  store: Store
  cfg: GoogleConfig
  key: Buffer
  fetch: Fetch
  now: () => Date
}

export const OAUTH_TTL_SECONDS = 600

// ------------------------------------------------------------------ connect

/**
 * Step 1: a one-use state + PKCE verifier, bound to this signed-in person. Returns where to send the browser.
 * `withWrite` also asks for the permission needed to put approved leave in the person's own calendar.
 */
export async function beginConnect(d: Deps, userId: string, withWrite = false): Promise<{ url: string; state: string }> {
  const state = newState()
  const pkce = newPkce()
  await d.store.oauthBegin(userId, sha256Hex(state), encrypt(pkce.verifier, ctx(userId, P, 'pkce'), d.key), OAUTH_TTL_SECONDS)
  return { url: buildAuthUrl(d.cfg, state, pkce.challenge, withWrite), state }
}

export type ConnectFailure = 'denied' | 'state' | 'missing_permission' | 'google' | 'network' | 'leave_setup'
export type ConnectResult = { ok: true; email: string; leaveSync: 'on' | 'not_granted' | 'untouched' } | { ok: false; reason: ConnectFailure }

const same = (a: string, b: string) => a.length === b.length && timingSafeEqual(Buffer.from(a), Buffer.from(b))

/**
 * Step 2 (the callback). `userId` is the CURRENTLY signed-in person (from the session, never from the
 * request). The state must match the browser's own cookie AND an unused, unexpired record that THIS person
 * created; otherwise nothing is exchanged. The code is exchanged on the server with the PKCE verifier.
 */
export async function completeConnect(
  d: Deps,
  a: { userId: string; state: string | null; cookieState: string | null; code: string | null; googleError: string | null; wantsLeaveSync?: boolean },
): Promise<ConnectResult> {
  if (!a.state || !a.cookieState || !same(a.state, a.cookieState)) return { ok: false, reason: 'state' }
  const verifierEnc = await d.store.oauthConsume(a.userId, sha256Hex(a.state)) // single use, and only for the person who began it
  if (!verifierEnc) return { ok: false, reason: 'state' }
  if (a.googleError) return { ok: false, reason: a.googleError === 'access_denied' ? 'denied' : 'google' }
  if (!a.code) return { ok: false, reason: 'google' }

  let verifier: string
  try { verifier = decrypt(verifierEnc, ctx(a.userId, P, 'pkce'), d.key) } catch { return { ok: false, reason: 'state' } }
  try {
    const t = await exchangeCode(d.cfg, a.code, verifier, d.fetch, d.now())
    if (!hasCalendarScope(t.scopes)) {
      await revokeToken(t.refreshToken ?? t.accessToken, d.fetch) // the person did not grant what we need: do not keep anything
      return { ok: false, reason: 'missing_permission' }
    }
    const acct = await fetchAccount(t.accessToken, d.fetch)
    await d.store.connectionSave({
      user: a.userId, email: acct.email, subject: acct.subject, scopes: t.scopes.join(' '),
      accessEnc: encrypt(t.accessToken, ctx(a.userId, P, 'access'), d.key),
      refreshEnc: t.refreshToken ? encrypt(t.refreshToken, ctx(a.userId, P, 'refresh'), d.key) : null,
      expires: t.expiresAt,
    })
    // Incremental authorisation: Google may hand back more scopes than were asked for this time.
    const write = hasCalendarWriteScope(t.scopes)
    try {
      await d.store.writeGrantSet(a.userId, write, Boolean(a.wantsLeaveSync) && write)
    } catch {
      return { ok: false, reason: 'leave_setup' }
    }
    return { ok: true, email: acct.email, leaveSync: a.wantsLeaveSync ? (write ? 'on' : 'not_granted') : 'untouched' }
  } catch (e) {
    return { ok: false, reason: e instanceof GoogleError && e.code === 'network' ? 'network' : 'google' }
  }
}

export const connectFailureText: Record<ConnectFailure, string> = {
  denied: 'Google Calendar was not connected: access was not granted. You can try again whenever you like.',
  state: 'The connection attempt could not be verified (it may have expired or been opened twice). Please start again from My Profile.',
  missing_permission: 'Google Calendar was not connected: the calendar permission was not granted. Tick the calendar permission on Google’s page and try again.',
  google: 'Google could not complete the connection. Please try again.',
  network: 'Google could not be reached. Please try again.',
  leave_setup: 'Google Calendar connected, but the approved-leave permission could not be saved. Ask your administrator to check database update 0022 and the server logs, then try again.',
}

// ------------------------------------------------------------- access token

/** A valid access token for this person; refreshes it when it has (nearly) expired. Revoked authorisation is recorded and reported. */
export async function getAccessToken(d: Deps, userId: string, force = false): Promise<{ token: string; email: string }> {
  const row = await d.store.tokensGet(userId)
  if (!row) throw new GoogleError('revoked', 'not connected')
  if (row.status !== 'active') throw new GoogleError('revoked', 'needs reconnect')
  const now = d.now().getTime()
  if (!force && row.encryptedAccess && row.expiresAt && row.expiresAt.getTime() - now > 60_000) {
    try { return { token: decrypt(row.encryptedAccess, ctx(userId, P, 'access'), d.key), email: row.email } } catch { /* fall through to refresh */ }
  }
  if (!row.encryptedRefresh) {
    await d.store.connectionMark(userId, 'expired')
    throw new GoogleError('revoked', 'no refresh token')
  }
  let refresh: string
  try { refresh = decrypt(row.encryptedRefresh, ctx(userId, P, 'refresh'), d.key) } catch {
    await d.store.connectionMark(userId, 'invalid')
    throw new GoogleError('revoked', 'undecryptable')
  }
  try {
    const t = await refreshAccessToken(d.cfg, refresh, d.fetch, d.now())
    await d.store.tokensUpdate(userId, encrypt(t.accessToken, ctx(userId, P, 'access'), d.key), t.expiresAt,
      t.refreshToken ? encrypt(t.refreshToken, ctx(userId, P, 'refresh'), d.key) : null) // no new refresh token: the old one is kept
    return { token: t.accessToken, email: row.email }
  } catch (e) {
    if (e instanceof GoogleError && e.code === 'revoked') await d.store.connectionMark(userId, 'revoked')
    throw e
  }
}

// --------------------------------------------------------------- disconnect

/** Revoke at Google (best effort) and delete the stored credentials. Returns whether Google confirmed the revocation. */
export async function disconnect(d: Deps, userId: string): Promise<{ removed: boolean; revokedAtGoogle: boolean }> {
  const row = await d.store.tokensGet(userId)
  let revoked = false
  if (row) {
    for (const [enc, purpose] of [[row.encryptedRefresh, 'refresh'], [row.encryptedAccess, 'access']] as const) {
      if (!enc || revoked) continue
      try { revoked = await revokeToken(decrypt(enc, ctx(userId, P, purpose), d.key), d.fetch) } catch { /* try the next one */ }
    }
  }
  const removed = await d.store.connectionRemove(userId) // credentials are removed even when Google could not be reached
  return { removed, revokedAtGoogle: revoked }
}

// -------------------------------------------------------------------- sync

export interface SyncResult { counts: SyncCounts; skipped: SkipCounts; found: number }

/** Import one finished-meetings day for one person. Reads only; writes only suggestions. */
export async function syncDay(d: Deps, a: { userId: string; date: string; timeZone: string; projects: ProjectRef[]; includeBusyWithoutGuests?: boolean }): Promise<SyncResult> {
  const { from, to } = dayWindow(a.date, a.timeZone)
  let at = await getAccessToken(d, a.userId)
  let events
  try {
    events = await listPrimaryEvents(at.token, from, to, a.timeZone, d.fetch)
  } catch (e) {
    if (!(e instanceof GoogleError) || e.code !== 'unauthorized') throw await markIfNeeded(d, a.userId, e)
    at = await getAccessToken(d, a.userId, true) // the token was refused: refresh once and retry
    try { events = await listPrimaryEvents(at.token, from, to, a.timeZone, d.fetch) } catch (e2) { throw await markIfNeeded(d, a.userId, e2, true) }
  }
  const { candidates, skipped } = normaliseEvents(events, { timeZone: a.timeZone, date: a.date, now: d.now(), includeBusyWithoutGuests: a.includeBusyWithoutGuests === true })
  const drafts = buildSuggestions(candidates, a.projects, a.timeZone)
  const items: SuggestionItem[] = drafts.map((x) => ({
    external_id: x.externalId, title: x.title, project_id: x.projectId, candidates: x.candidateProjectIds, task: x.task, description: x.description,
    start_time: x.startTime, end_time: x.endTime, response: x.response, source_updated: x.sourceUpdated?.toISOString() ?? null,
  }))
  const counts = await d.store.syncSuggestions(a.userId, at.email, a.date, items)
  return { counts, skipped, found: drafts.length }
}

async function markIfNeeded(d: Deps, userId: string, e: unknown, afterRetry = false): Promise<unknown> {
  if (e instanceof GoogleError) {
    if (e.code === 'missing_permission') await d.store.connectionMark(userId, 'missing_permission')
    else if (e.code === 'unauthorized' && afterRetry) await d.store.connectionMark(userId, 'revoked')
  }
  return e
}

/** A safe sentence for the person, and whether they must reconnect. */
export function explainError(e: unknown): { text: string; reconnect: boolean } {
  if (e instanceof GoogleError) return { text: friendlyGoogleError(e.code === 'unauthorized' ? 'revoked' : e.code), reconnect: NEEDS_RECONNECT.includes(e.code) || e.code === 'unauthorized' }
  return { text: 'The suggestions could not be loaded. Please try again.', reconnect: false }
}
