// The Jira Cloud connection and import logic (update 0020), written against a small Store interface and an
// injectable fetch, so the whole flow is tested without Atlassian or a database. The real Store (runtime.ts) calls
// the service-role-only database functions of 0019 / 0020.
import { timingSafeEqual } from 'node:crypto'
import { ctx, decrypt, encrypt, sha256Hex } from '../crypto'
import type { JiraConfig } from './config'
import { friendlyJiraError, JiraError, NEEDS_RECONNECT } from './errors'
import {
  activityJql, listIssueChangelog, listIssueWorklogs, normaliseActivity, normaliseWorklogs, searchIssues, worklogJql,
  type IssueRef, type JiraItem, type JiraSkipCounts, type RawHistory, type RawWorklog,
} from './jira-api'
import { buildAuthUrl, exchangeCode, fetchAccount, fetchSites, hasWorkScope, newState, refreshAccessToken, type Fetch, type JiraSite } from './oauth'

export const PROVIDER_JIRA = 'jira'
const P = PROVIDER_JIRA
export const OAUTH_TTL_SECONDS = 600
/** A second "Get Suggestions" within this many seconds is refused: each one makes several calls to Jira. */
export const SYNC_COOLDOWN_SECONDS = 8

export interface TokenRow {
  connectionId: string
  email: string
  status: 'active' | 'needs_reconnect'
  encryptedAccess: string | null
  encryptedRefresh: string | null
  expiresAt: Date | null
}

export interface ConnectionInfo {
  accountId: string
  siteId: string | null
  siteName: string | null
  sites: JiraSite[]
  lastSyncedAt: Date | null
}

export interface SyncCounts { inserted: number; updated: number; withdrawn: number; recorded_changes: number; unchanged: number }

export interface Store {
  oauthBegin(user: string, stateHash: string, verifierEnc: string, ttlSeconds: number): Promise<void>
  oauthConsume(user: string, stateHash: string): Promise<string | null>
  connectionSave(a: { user: string; email: string; accountId: string; scopes: string; accessEnc: string; refreshEnc: string | null; expires: Date; sites: JiraSite[] }): Promise<string>
  connectionInfo(user: string): Promise<ConnectionInfo | null>
  tokensGet(user: string): Promise<TokenRow | null>
  tokensUpdate(user: string, accessEnc: string, expires: Date, refreshEnc: string | null): Promise<boolean>
  connectionMark(user: string, detail: 'revoked' | 'expired' | 'missing_permission' | 'invalid'): Promise<void>
  connectionRemove(user: string): Promise<boolean>
  syncSuggestions(user: string, site: string, date: string, items: JiraItem[]): Promise<SyncCounts>
}

export interface Deps {
  store: Store
  cfg: JiraConfig
  key: Buffer
  fetch: Fetch
  now: () => Date
}

// ------------------------------------------------------------------ connect

/**
 * Step 1: a one-use state bound to this signed-in person. Atlassian documents no PKCE for 3LO, so the table's
 * verifier column holds a throw-away encrypted marker; the state itself is random, single-use, hashed at rest,
 * expires after 10 minutes, and must also match the browser's HttpOnly cookie.
 */
export async function beginConnect(d: Deps, userId: string): Promise<{ url: string; state: string }> {
  const state = newState()
  await d.store.oauthBegin(userId, sha256Hex(state), encrypt('no-pkce', ctx(userId, P, 'pkce'), d.key), OAUTH_TTL_SECONDS)
  return { url: buildAuthUrl(d.cfg, state), state }
}

export type ConnectFailure = 'denied' | 'state' | 'missing_permission' | 'no_site' | 'atlassian' | 'network'
export type ConnectResult = { ok: true; email: string; sites: number; needsSite: boolean } | { ok: false; reason: ConnectFailure }

const same = (a: string, b: string) => a.length === b.length && timingSafeEqual(Buffer.from(a), Buffer.from(b))

/**
 * Step 2 (the callback). `userId` is the CURRENTLY signed-in person (from the session, never from the request).
 * The state must match the browser's own cookie AND an unused, unexpired record THIS person created; otherwise
 * nothing is exchanged. The code is exchanged on the server only.
 */
export async function completeConnect(
  d: Deps,
  a: { userId: string; state: string | null; cookieState: string | null; code: string | null; atlassianError: string | null },
): Promise<ConnectResult> {
  if (!a.state || !a.cookieState || !same(a.state, a.cookieState)) return { ok: false, reason: 'state' }
  const marker = await d.store.oauthConsume(a.userId, sha256Hex(a.state)) // single use, and only for the person who began it
  if (!marker) return { ok: false, reason: 'state' }
  if (a.atlassianError) return { ok: false, reason: a.atlassianError === 'access_denied' ? 'denied' : 'atlassian' }
  if (!a.code) return { ok: false, reason: 'atlassian' }

  try {
    const t = await exchangeCode(d.cfg, a.code, d.fetch, d.now())
    if (!hasWorkScope(t.scopes)) return { ok: false, reason: 'missing_permission' } // nothing is kept
    const [acct, sites] = await Promise.all([fetchAccount(t.accessToken, d.fetch), fetchSites(t.accessToken, d.fetch)])
    if (!sites.length) return { ok: false, reason: 'no_site' } // nothing is kept
    await d.store.connectionSave({
      user: a.userId, email: acct.email, accountId: acct.accountId, scopes: t.scopes.join(' '),
      accessEnc: encrypt(t.accessToken, ctx(a.userId, P, 'access'), d.key),
      refreshEnc: t.refreshToken ? encrypt(t.refreshToken, ctx(a.userId, P, 'refresh'), d.key) : null,
      expires: t.expiresAt, sites,
    })
    const info = await d.store.connectionInfo(a.userId)
    return { ok: true, email: acct.email, sites: sites.length, needsSite: !info?.siteId }
  } catch (e) {
    if (e instanceof JiraError && e.code === 'network') return { ok: false, reason: 'network' }
    return { ok: false, reason: 'atlassian' }
  }
}

export const connectFailureText: Record<ConnectFailure, string> = {
  denied: 'Jira was not connected: access was not granted. You can try again whenever you like.',
  state: 'The connection attempt could not be verified (it may have expired or been opened twice). Please start again from My Profile.',
  missing_permission: 'Jira was not connected: the permission to read Jira work was not granted. Approve the access on Atlassian’s page and try again.',
  no_site: 'Jira was not connected: this Atlassian account has no Jira site that could be reached with this permission. Choose a site that has Jira on the consent page, or ask the System Administrator.',
  atlassian: 'Atlassian could not complete the connection. Please try again.',
  network: 'Atlassian could not be reached. Please try again.',
}

// ------------------------------------------------------------- access token

/**
 * A valid access token for this person; refreshes it when it has (nearly) expired. Atlassian rotates refresh tokens:
 * the NEW refresh token is always stored (the old one stops working). Revoked authorisation is recorded and reported.
 */
export async function getAccessToken(d: Deps, userId: string, force = false): Promise<{ token: string; email: string }> {
  const row = await d.store.tokensGet(userId)
  if (!row) throw new JiraError('revoked', 'not connected')
  if (row.status !== 'active') throw new JiraError('revoked', 'needs reconnect')
  const now = d.now().getTime()
  if (!force && row.encryptedAccess && row.expiresAt && row.expiresAt.getTime() - now > 60_000) {
    try { return { token: decrypt(row.encryptedAccess, ctx(userId, P, 'access'), d.key), email: row.email } } catch { /* fall through to refresh */ }
  }
  if (!row.encryptedRefresh) {
    await d.store.connectionMark(userId, 'expired')
    throw new JiraError('revoked', 'no refresh token')
  }
  let refresh: string
  try { refresh = decrypt(row.encryptedRefresh, ctx(userId, P, 'refresh'), d.key) } catch {
    await d.store.connectionMark(userId, 'invalid')
    throw new JiraError('revoked', 'undecryptable')
  }
  try {
    const t = await refreshAccessToken(d.cfg, refresh, d.fetch, d.now())
    await d.store.tokensUpdate(userId, encrypt(t.accessToken, ctx(userId, P, 'access'), d.key), t.expiresAt,
      t.refreshToken ? encrypt(t.refreshToken, ctx(userId, P, 'refresh'), d.key) : null)
    return { token: t.accessToken, email: row.email }
  } catch (e) {
    if (e instanceof JiraError && e.code === 'revoked') await d.store.connectionMark(userId, 'revoked')
    throw e
  }
}

// --------------------------------------------------------------- disconnect

/**
 * Atlassian documents no endpoint to revoke a 3LO token, so disconnecting deletes the stored credentials here
 * (the tokens are no longer used or kept). The person can also remove the app at id.atlassian.com → Connected apps.
 */
export async function disconnect(d: Deps, userId: string): Promise<{ removed: boolean }> {
  return { removed: await d.store.connectionRemove(userId) }
}

// -------------------------------------------------------------------- sync

export interface SyncResult { counts: SyncCounts; skipped: JiraSkipCounts; worklogs: number; activities: number; activityNote: string | null }

const BATCH = 5
async function mapBatched<T, R>(list: T[], fn: (x: T) => Promise<R>): Promise<R[]> {
  const out: R[] = []
  for (let i = 0; i < list.length; i += BATCH) out.push(...(await Promise.all(list.slice(i, i + BATCH).map(fn))))
  return out
}

/** Import one day of the person's own Jira work for the chosen site. Reads only; writes only suggestions. */
export async function syncDay(d: Deps, a: { userId: string; date: string; timeZone: string }): Promise<SyncResult> {
  const info = await d.store.connectionInfo(a.userId)
  if (!info) throw new JiraError('revoked', 'not connected')
  if (!info.siteId) throw new JiraError('no_site', 'no site chosen')
  if (info.lastSyncedAt && d.now().getTime() - info.lastSyncedAt.getTime() < SYNC_COOLDOWN_SECONDS * 1000) throw new JiraError('cooldown', 'cooldown')

  let at = await getAccessToken(d, a.userId)
  let read
  try {
    read = await readDay(at.token, info.siteId, info.accountId, a, d)
  } catch (e) {
    if (!(e instanceof JiraError) || e.code !== 'unauthorized') throw await markIfNeeded(d, a.userId, e)
    at = await getAccessToken(d, a.userId, true) // the token was refused: refresh once and retry
    try { read = await readDay(at.token, info.siteId, info.accountId, a, d) } catch (e2) { throw await markIfNeeded(d, a.userId, e2, true) }
  }
  const counts = await d.store.syncSuggestions(a.userId, info.siteId, a.date, read.items)
  return { counts, skipped: read.skipped, worklogs: read.worklogs, activities: read.activities, activityNote: read.activityNote }
}

async function readDay(token: string, cloud: string, accountId: string, a: { date: string; timeZone: string }, d: Deps) {
  const o = { accountId, timeZone: a.timeZone, date: a.date, now: d.now() }
  const f = d.fetch

  // TYPE A: worklogs. A search failure is fatal for the day: nothing is imported or withdrawn.
  const wIssues = await searchIssues(token, cloud, worklogJql(a.date), f)
  const wLists: { issue: IssueRef; worklogs: RawWorklog[] }[] = await mapBatched(wIssues, async (issue) => ({ issue, worklogs: await listIssueWorklogs(token, cloud, issue.key, f) }))
  const w = normaliseWorklogs(wLists, o)

  // TYPE B: status changes made by this person. If this site cannot answer the query, only the activity part is
  // left out (and said so); worklogs are still imported. A changelog that cannot be read in full is fatal (never guess).
  let activity: { items: JiraItem[]; skipped: JiraSkipCounts } = { items: [], skipped: {} }
  let activityNote: string | null = null
  try {
    const aIssues = await searchIssues(token, cloud, activityJql(a.date), f)
    const aLists: { issue: IssueRef; history: RawHistory[] }[] = await mapBatched(aIssues, async (issue) => ({ issue, history: await listIssueChangelog(token, cloud, issue.key, f) }))
    activity = normaliseActivity(aLists, w.issueKeys, o)
  } catch (e) {
    if (e instanceof JiraError && e.code === 'unsupported') activityNote = 'This Jira site could not list your status changes, so only worklogs were imported.'
    else throw e
  }
  const skipped: JiraSkipCounts = { ...w.skipped }
  for (const [k, v] of Object.entries(activity.skipped)) skipped[k as keyof JiraSkipCounts] = (skipped[k as keyof JiraSkipCounts] ?? 0) + (v ?? 0)
  return { items: [...w.items, ...activity.items], skipped, worklogs: w.items.length, activities: activity.items.length, activityNote }
}

async function markIfNeeded(d: Deps, userId: string, e: unknown, afterRetry = false): Promise<unknown> {
  if (e instanceof JiraError) {
    if (e.code === 'missing_permission') await d.store.connectionMark(userId, 'missing_permission')
    else if (e.code === 'unauthorized' && afterRetry) await d.store.connectionMark(userId, 'revoked')
  }
  return e
}

/** A safe sentence for the person, and whether they must reconnect. */
export function explainError(e: unknown): { text: string; reconnect: boolean } {
  if (e instanceof JiraError) return { text: friendlyJiraError(e.code === 'unauthorized' ? 'revoked' : e.code), reconnect: NEEDS_RECONNECT.includes(e.code) || e.code === 'unauthorized' }
  return { text: 'The Jira suggestions could not be loaded. Please try again.', reconnect: false }
}
