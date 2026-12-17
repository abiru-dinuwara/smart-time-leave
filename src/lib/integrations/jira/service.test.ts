// End-to-end flow tests of the Jira integration with an IN-MEMORY store and a MOCKED Atlassian / Jira.
// These prove OUR logic (state, token handling, rotation, refresh, revocation, disconnect, import, isolation).
// They are NOT a test against real Atlassian: that needs a real OAuth app and a real Jira (see docs/UPDATE-0020-JIRA.md).
import test from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes } from 'node:crypto'
import { ctx, decrypt, sha256Hex } from '../crypto'
import { beginConnect, completeConnect, disconnect, explainError, getAccessToken, syncDay, type ConnectionInfo, type Deps, type Store, type SyncCounts, type TokenRow } from './service'
import { JiraError } from './errors'
import type { JiraItem } from './jira-api'
import type { JiraSite } from './oauth'

const KEY = randomBytes(32)
const CFG = { clientId: 'cid', clientSecret: 'csecret', redirectUri: 'http://localhost:3000/api/integrations/jira/callback' }
const P = 'jira'
const SITE1 = '1324a887-45db-1bf4-1e99-ef0ff456d421'
const SITE2 = '2324a887-45db-1bf4-1e99-ef0ff456d421'
const ME = 'acc-emp1'
const TZ = 'Asia/Colombo'
const DATE = '2026-12-17'

// ---------------------------------------------------------------- in-memory store (mirrors the SQL functions)
class MemStore implements Store {
  tx = new Map<string, { user: string; verifier: string; expires: number }>()
  conn = new Map<string, TokenRow & { accountId: string; siteId: string | null; sites: JiraSite[]; lastSyncedAt: Date | null; detail?: string }>()
  suggestions = new Map<string, JiraItem & { user: string; site: string; date: string }>()
  synced: { user: string; site: string; date: string; items: JiraItem[] }[] = []
  now = () => Date.now()
  async oauthBegin(user: string, h: string, v: string, ttl: number) { this.tx.set(h, { user, verifier: v, expires: this.now() + ttl * 1000 }) }
  async oauthConsume(user: string, h: string) {
    const t = this.tx.get(h)
    if (!t || t.user !== user || t.expires < this.now()) return null
    this.tx.delete(h); return t.verifier
  }
  async connectionSave(a: { user: string; email: string; accountId: string; scopes: string; accessEnc: string; refreshEnc: string | null; expires: Date; sites: JiraSite[] }) {
    const old = this.conn.get(a.user)
    const same = old && old.accountId === a.accountId
    const keep = same && old.siteId && a.sites.some((s) => s.id === old.siteId) ? old.siteId : null
    this.conn.set(a.user, {
      connectionId: `c-${a.user}`, email: a.email, accountId: a.accountId, status: 'active', encryptedAccess: a.accessEnc,
      encryptedRefresh: a.refreshEnc ?? (same ? old.encryptedRefresh : null), expiresAt: a.expires, sites: a.sites,
      siteId: keep ?? (a.sites.length === 1 ? a.sites[0].id : null), lastSyncedAt: same ? old.lastSyncedAt : null,
    })
    return `c-${a.user}`
  }
  async connectionInfo(user: string): Promise<ConnectionInfo | null> {
    const c = this.conn.get(user); if (!c) return null
    return { accountId: c.accountId, siteId: c.siteId, siteName: c.sites.find((s) => s.id === c.siteId)?.name ?? null, sites: c.sites, lastSyncedAt: c.lastSyncedAt }
  }
  async tokensGet(user: string) { return this.conn.get(user) ?? null }
  async tokensUpdate(user: string, access: string, expires: Date, refresh: string | null) {
    const c = this.conn.get(user); if (!c || c.status !== 'active') return false
    c.encryptedAccess = access; c.expiresAt = expires; if (refresh) c.encryptedRefresh = refresh; return true
  }
  async connectionMark(user: string, detail: 'revoked' | 'expired' | 'missing_permission' | 'invalid') {
    const c = this.conn.get(user); if (c) { c.status = 'needs_reconnect'; c.detail = detail; c.encryptedAccess = null; c.encryptedRefresh = null; c.expiresAt = null }
  }
  async connectionRemove(user: string) { return this.conn.delete(user) }
  async syncSuggestions(user: string, site: string, date: string, items: JiraItem[]): Promise<SyncCounts> {
    this.synced.push({ user, site, date, items })
    const c: SyncCounts = { inserted: 0, updated: 0, withdrawn: 0, recorded_changes: 0, unchanged: 0 }
    for (const i of items) {
      const k = `${user}|${site}|${i.external_id}`
      if (this.suggestions.has(k)) c.unchanged++
      else { this.suggestions.set(k, { ...i, user, site, date }); c.inserted++ }
    }
    const c2 = this.conn.get(user); if (c2) c2.lastSyncedAt = new Date(this.now())
    return c
  }
}

// ---------------------------------------------------------------- mocked Atlassian
type Reply = { status: number; json?: unknown; headers?: Record<string, string> }
type Handler = (url: URL, method: string, body: Record<string, unknown> | null, auth: string | null) => Reply | undefined
interface Mock { f: typeof fetch; log: { url: string; method: string; body: Record<string, unknown> | null; auth: string | null }[]; with(h: Handler): void }

const issueJson = (id: number, key: string, summary: string, proj: string) => ({ id: String(id), key, fields: { summary, project: { key: proj } } })

function atlassian(opts: { tokens?: { access: string; refresh: string }[]; sites?: unknown[]; scope?: string; worklogs?: Record<string, unknown[]>; history?: Record<string, unknown[]>; worklogIssues?: unknown[]; activityIssues?: unknown[] } = {}): Mock {
  const tokens = [...(opts.tokens ?? [{ access: 'AT1', refresh: 'RT1' }])]
  const log: Mock['log'] = []
  const extra: Handler[] = []
  const f = (async (input: string, init?: RequestInit) => {
    const url = new URL(input)
    const method = init?.method ?? 'GET'
    const body = typeof init?.body === 'string' ? JSON.parse(init.body) as Record<string, unknown> : null
    const auth = ((init?.headers ?? {}) as Record<string, string>).Authorization ?? null
    log.push({ url: input, method, body, auth })
    const reply = (r: Reply) => new Response(JSON.stringify(r.json ?? {}), { status: r.status, headers: r.headers })
    for (const h of extra) { const r = h(url, method, body, auth); if (r) return reply(r) }
    if (url.pathname === '/oauth/token') {
      const t = tokens.shift() ?? { access: 'ATx', refresh: 'RTx' }
      return reply({ status: 200, json: { access_token: t.access, refresh_token: t.refresh, expires_in: 3600, scope: opts.scope ?? 'read:jira-work read:jira-user read:me offline_access' } })
    }
    if (url.pathname === '/me') return reply({ status: 200, json: { account_id: ME, email: 'emp1@corp.test', name: 'Emp One' } })
    if (url.pathname === '/oauth/token/accessible-resources') return reply({ status: 200, json: opts.sites ?? [{ id: SITE1, name: 'Corp', url: 'https://corp.atlassian.net', scopes: ['read:jira-work'] }] })
    if (url.pathname.endsWith('/rest/api/3/search/jql')) {
      const jql = String(body?.jql ?? '')
      return reply({ status: 200, json: { issues: jql.startsWith('worklogAuthor') ? (opts.worklogIssues ?? []) : (opts.activityIssues ?? []), isLast: true } })
    }
    const wlm = /\/issue\/([A-Z0-9-]+)\/worklog$/.exec(url.pathname)
    if (wlm) { const w = opts.worklogs?.[wlm[1]] ?? []; return reply({ status: 200, json: { worklogs: w, total: w.length } }) }
    const chm = /\/issue\/([A-Z0-9-]+)\/changelog$/.exec(url.pathname)
    if (chm) { const v = opts.history?.[chm[1]] ?? []; return reply({ status: 200, json: { values: v, isLast: true, total: v.length } }) }
    return reply({ status: 404 })
  }) as unknown as typeof fetch
  return { f, log, with: (h) => { extra.unshift(h) } }
}

function setup(m: Mock, store = new MemStore(), clock = { t: new Date('2026-12-17T12:30:00Z') }) {
  const d: Deps = { store, cfg: CFG, key: KEY, fetch: m.f, now: () => clock.t }
  store.now = () => clock.t.getTime()   // the store follows the test clock, never the wall clock
  return { d, store, clock }
}

async function connect(d: Deps, user: string) {
  const b = await beginConnect(d, user)
  return completeConnect(d, { userId: user, state: b.state, cookieState: b.state, code: 'CODE', atlassianError: null })
}

// ---------------------------------------------------------------- connect
test('connect: state is stored hashed, tokens are encrypted per person, and the account and site are recorded', async () => {
  const m = atlassian()
  const { d, store } = setup(m)
  const b = await beginConnect(d, 'u1')
  assert.ok(b.url.startsWith('https://auth.atlassian.com/authorize?'))
  assert.ok(store.tx.has(sha256Hex(b.state)) && !store.tx.has(b.state), 'only the hash of the state is stored')
  const r = await completeConnect(d, { userId: 'u1', state: b.state, cookieState: b.state, code: 'CODE', atlassianError: null })
  assert.deepEqual(r, { ok: true, email: 'emp1@corp.test', sites: 1, needsSite: false })
  const row = store.conn.get('u1')!
  assert.ok(row.encryptedAccess!.startsWith('v1.') && !row.encryptedAccess!.includes('AT1'))
  assert.equal(decrypt(row.encryptedAccess!, ctx('u1', P, 'access'), KEY), 'AT1')
  assert.equal(decrypt(row.encryptedRefresh!, ctx('u1', P, 'refresh'), KEY), 'RT1')
  assert.throws(() => decrypt(row.encryptedRefresh!, ctx('u2', P, 'refresh'), KEY), 'a stored value cannot be reused for another person')
  assert.equal(row.accountId, ME); assert.equal(row.siteId, SITE1)
  // the token request carried the code, never the person's identity beyond the code
  const tokenCall = m.log.find((l) => l.url.endsWith('/oauth/token'))!
  assert.equal(tokenCall.body?.grant_type, 'authorization_code'); assert.equal(tokenCall.body?.code, 'CODE')
})

test('connect: several sites mean the person must choose one', async () => {
  const sites = [{ id: SITE1, name: 'Corp', url: 'https://corp.atlassian.net', scopes: ['read:jira-work'] }, { id: SITE2, name: 'Lab', url: 'https://lab.atlassian.net', scopes: ['read:jira-work'] }]
  const { d, store } = setup(atlassian({ sites }))
  const r = await connect(d, 'u1')
  assert.deepEqual(r, { ok: true, email: 'emp1@corp.test', sites: 2, needsSite: true })
  assert.equal(store.conn.get('u1')!.siteId, null)
  await assert.rejects(syncDay(d, { userId: 'u1', date: DATE, timeZone: TZ }), (e: unknown) => e instanceof JiraError && e.code === 'no_site')
})

test('connect: a callback with a missing, wrong or foreign state exchanges nothing', async () => {
  const m = atlassian()
  const { d, store } = setup(m)
  const b = await beginConnect(d, 'u1')
  const before = m.log.length
  assert.deepEqual(await completeConnect(d, { userId: 'u1', state: b.state, cookieState: null, code: 'C', atlassianError: null }), { ok: false, reason: 'state' })
  assert.deepEqual(await completeConnect(d, { userId: 'u1', state: b.state, cookieState: 'other', code: 'C', atlassianError: null }), { ok: false, reason: 'state' })
  assert.deepEqual(await completeConnect(d, { userId: 'u1', state: null, cookieState: b.state, code: 'C', atlassianError: null }), { ok: false, reason: 'state' })
  // another signed-in person using this person's state (user binding)
  assert.deepEqual(await completeConnect(d, { userId: 'u2', state: b.state, cookieState: b.state, code: 'C', atlassianError: null }), { ok: false, reason: 'state' })
  assert.equal(m.log.length, before, 'no request reached Atlassian')
  assert.equal(store.conn.size, 0)
})

test('connect: a state works once only (replay) and expires after ten minutes', async () => {
  const { d, store, clock } = setup(atlassian())
  const b = await beginConnect(d, 'u1')
  assert.equal((await completeConnect(d, { userId: 'u1', state: b.state, cookieState: b.state, code: 'C', atlassianError: null })).ok, true)
  assert.deepEqual(await completeConnect(d, { userId: 'u1', state: b.state, cookieState: b.state, code: 'C', atlassianError: null }), { ok: false, reason: 'state' })
  const b2 = await beginConnect(d, 'u1')
  store.now = () => clock.t.getTime() + 11 * 60_000
  assert.deepEqual(await completeConnect(d, { userId: 'u1', state: b2.state, cookieState: b2.state, code: 'C', atlassianError: null }), { ok: false, reason: 'state' })
})

test('connect: the person declining on Atlassian, or a missing permission or site, keeps nothing', async () => {
  const a = setup(atlassian())
  const b = await beginConnect(a.d, 'u1')
  assert.deepEqual(await completeConnect(a.d, { userId: 'u1', state: b.state, cookieState: b.state, code: null, atlassianError: 'access_denied' }), { ok: false, reason: 'denied' })
  assert.equal(a.store.conn.size, 0)

  const noScope = setup(atlassian({ scope: 'read:me offline_access' }))
  assert.deepEqual(await connect(noScope.d, 'u1'), { ok: false, reason: 'missing_permission' })
  assert.equal(noScope.store.conn.size, 0)

  const noSite = setup(atlassian({ sites: [{ id: SITE1, name: 'Wiki', url: 'https://x', scopes: ['read:confluence-content.all'] }] }))
  assert.deepEqual(await connect(noSite.d, 'u1'), { ok: false, reason: 'no_site' })
  assert.equal(noSite.store.conn.size, 0)
})

test('connect: each employee has their OWN connection and tokens (isolation)', async () => {
  const m = atlassian({ tokens: [{ access: 'AT-A', refresh: 'RT-A' }, { access: 'AT-B', refresh: 'RT-B' }] })
  const { d, store } = setup(m)
  await connect(d, 'userA'); await connect(d, 'userB')
  assert.equal(decrypt(store.conn.get('userA')!.encryptedAccess!, ctx('userA', P, 'access'), KEY), 'AT-A')
  assert.equal(decrypt(store.conn.get('userB')!.encryptedAccess!, ctx('userB', P, 'access'), KEY), 'AT-B')
  assert.throws(() => decrypt(store.conn.get('userA')!.encryptedAccess!, ctx('userB', P, 'access'), KEY))
})

// ---------------------------------------------------------------- tokens
test('token refresh: an expired access token is refreshed and the NEW rotating refresh token replaces the old one', async () => {
  const m = atlassian({ tokens: [{ access: 'AT1', refresh: 'RT1' }, { access: 'AT2', refresh: 'RT2' }] })
  const { d, store, clock } = setup(m)
  await connect(d, 'u1')
  clock.t = new Date(clock.t.getTime() + 2 * 3600_000) // two hours later: access token expired
  const t = await getAccessToken(d, 'u1')
  assert.equal(t.token, 'AT2')
  assert.equal(decrypt(store.conn.get('u1')!.encryptedRefresh!, ctx('u1', P, 'refresh'), KEY), 'RT2')
  const refreshCall = m.log.filter((l) => l.url.endsWith('/oauth/token')).pop()!
  assert.equal(refreshCall.body?.grant_type, 'refresh_token'); assert.equal(refreshCall.body?.refresh_token, 'RT1')
  // a valid token is reused without calling Atlassian again
  const n = m.log.length
  assert.equal((await getAccessToken(d, 'u1')).token, 'AT2'); assert.equal(m.log.length, n)
})

test('revoked access: the connection is marked "reconnect needed", credentials are wiped and the person is told', async () => {
  const m = atlassian()
  const { d, store, clock } = setup(m)
  await connect(d, 'u1')
  clock.t = new Date(clock.t.getTime() + 2 * 3600_000)
  m.with((url) => url.pathname === '/oauth/token' ? { status: 403, json: { error: 'invalid_grant' } } : undefined)
  await assert.rejects(getAccessToken(d, 'u1'), (e: unknown) => e instanceof JiraError && e.code === 'revoked')
  const row = store.conn.get('u1')!
  assert.equal(row.status, 'needs_reconnect'); assert.equal(row.detail, 'revoked'); assert.equal(row.encryptedAccess, null); assert.equal(row.encryptedRefresh, null)
  const x = explainError(new JiraError('revoked', 'x'))
  assert.equal(x.reconnect, true); assert.ok(x.text.includes('Reconnect Jira'))
  await assert.rejects(getAccessToken(d, 'u1'), (e: unknown) => e instanceof JiraError && e.code === 'revoked')
})

test('disconnect deletes the stored credentials (no Atlassian revoke endpoint is called) and is safe to repeat', async () => {
  const m = atlassian()
  const { d, store } = setup(m)
  await connect(d, 'u1')
  const n = m.log.length
  assert.deepEqual(await disconnect(d, 'u1'), { removed: true })
  assert.equal(store.conn.has('u1'), false); assert.equal(m.log.length, n)
  assert.deepEqual(await disconnect(d, 'u1'), { removed: false })
})

// ---------------------------------------------------------------- import
const WL = (id: string, started: string, secs: number, acc = ME) => ({ id, author: { accountId: acc }, started, timeSpentSeconds: secs })
const H = (id: string, at: string, acc: string, from: string, to: string) => ({ id, author: { accountId: acc }, created: at, items: [{ field: 'status', fromString: from, toString: to }] })

test('import: worklogs and own status changes of the chosen site become items; others\' work is ignored', async () => {
  const m = atlassian({
    worklogIssues: [issueJson(1, 'PAY-102', 'Implement payroll API', 'PAY')],
    activityIssues: [issueJson(1, 'PAY-102', 'Implement payroll API', 'PAY'), issueJson(2, 'WEB-7', 'Fix header', 'WEB')],
    worklogs: { 'PAY-102': [WL('9001', '2026-12-17T09:00:00.000+0530', 7200), WL('9002', '2026-12-17T13:00:00.000+0530', 3600, 'colleague')] },
    history: {
      'PAY-102': [H('1', '2026-12-17T15:00:00.000+0530', ME, 'In Progress', 'Done')],
      'WEB-7': [H('2', '2026-12-17T10:00:00.000+0530', ME, 'To Do', 'In Progress'), H('3', '2026-12-17T11:00:00.000+0530', 'colleague', 'In Progress', 'Done')],
    },
  })
  const { d, store } = setup(m)
  await connect(d, 'u1')
  const r = await syncDay(d, { userId: 'u1', date: DATE, timeZone: TZ })
  assert.equal(r.worklogs, 1); assert.equal(r.activities, 1) // PAY-102 status change is covered by its worklog
  assert.deepEqual(store.synced[0].items.map((i) => i.external_id).sort(), [`activity:2:${DATE}`, 'worklog:9001'])
  assert.equal(store.synced[0].site, SITE1)
  const w = store.synced[0].items.find((i) => i.kind === 'worklog')!
  assert.equal(w.start_time, '09:00'); assert.equal(w.end_time, '11:00')
  const a = store.synced[0].items.find((i) => i.kind === 'activity')!
  assert.equal(a.start_time, undefined); assert.equal(a.end_time, undefined)
  assert.deepEqual(r.counts, { inserted: 2, updated: 0, withdrawn: 0, recorded_changes: 0, unchanged: 0 })
  // the API was only ever read, and only through the cloud-id address
  assert.ok(m.log.filter((l) => l.url.includes('/ex/jira/')).every((l) => l.url.includes(`/ex/jira/${SITE1}/`)))
  assert.ok(m.log.filter((l) => l.method !== 'GET').every((l) => l.url.endsWith('/search/jql') || l.url.endsWith('/oauth/token')), 'no write call to Jira')
})

test('import: running it again creates no duplicates', async () => {
  const m = atlassian({ worklogIssues: [issueJson(1, 'PAY-102', 's', 'PAY')], worklogs: { 'PAY-102': [WL('9001', '2026-12-17T09:00:00.000+0530', 3600)] } })
  const { d, store, clock } = setup(m)
  await connect(d, 'u1')
  await syncDay(d, { userId: 'u1', date: DATE, timeZone: TZ })
  clock.t = new Date(clock.t.getTime() + 60_000)   // past the cooldown
  const r2 = await syncDay(d, { userId: 'u1', date: DATE, timeZone: TZ })
  assert.equal(store.suggestions.size, 1); assert.equal(r2.counts.inserted, 0); assert.equal(r2.counts.unchanged, 1)
})

test('import: two people on the same site keep separate suggestions', async () => {
  const m = atlassian({ tokens: [{ access: 'A', refresh: 'RA' }, { access: 'B', refresh: 'RB' }], worklogIssues: [issueJson(1, 'PAY-102', 's', 'PAY')], worklogs: { 'PAY-102': [WL('9001', '2026-12-17T09:00:00.000+0530', 3600)] } })
  const { d, store } = setup(m)
  await connect(d, 'u1'); await connect(d, 'u2')
  await syncDay(d, { userId: 'u1', date: DATE, timeZone: TZ }); await syncDay(d, { userId: 'u2', date: DATE, timeZone: TZ })
  assert.deepEqual([...store.suggestions.keys()].sort(), [`u1|${SITE1}|worklog:9001`, `u2|${SITE1}|worklog:9001`])
})

test('import: a refused access token is refreshed once and the import is retried', async () => {
  const m = atlassian({ tokens: [{ access: 'AT1', refresh: 'RT1' }, { access: 'AT2', refresh: 'RT2' }], worklogIssues: [issueJson(1, 'PAY-1', 's', 'PAY')], worklogs: { 'PAY-1': [WL('1', '2026-12-17T09:00:00.000+0530', 3600)] } })
  const { d, store } = setup(m)
  await connect(d, 'u1')
  let refused = false
  m.with((url, _m, _b, auth) => url.pathname.includes('/search/jql') && auth === 'Bearer AT1' && !refused ? (refused = true, { status: 401 }) : undefined)
  const r = await syncDay(d, { userId: 'u1', date: DATE, timeZone: TZ })
  assert.equal(r.worklogs, 1); assert.equal(store.conn.get('u1')!.status, 'active')
  assert.equal(decrypt(store.conn.get('u1')!.encryptedRefresh!, ctx('u1', P, 'refresh'), KEY), 'RT2')
})

test('import: a site that cannot list status changes still imports worklogs, and says so', async () => {
  const m = atlassian({ worklogIssues: [issueJson(1, 'PAY-1', 's', 'PAY')], worklogs: { 'PAY-1': [WL('1', '2026-12-17T09:00:00.000+0530', 3600)] } })
  m.with((url, _m, body) => url.pathname.includes('/search/jql') && String(body?.jql).startsWith('status CHANGED') ? { status: 400 } : undefined)
  const { d } = setup(m)
  await connect(d, 'u1')
  const r = await syncDay(d, { userId: 'u1', date: DATE, timeZone: TZ })
  assert.equal(r.worklogs, 1); assert.ok(r.activityNote?.includes('only worklogs were imported'))
})

test('import: an unreadable worklog search fails the whole day and changes nothing', async () => {
  const m = atlassian()
  m.with((url) => url.pathname.includes('/search/jql') ? { status: 400 } : undefined)
  const { d, store } = setup(m)
  await connect(d, 'u1')
  await assert.rejects(syncDay(d, { userId: 'u1', date: DATE, timeZone: TZ }), (e: unknown) => e instanceof JiraError && e.code === 'unsupported')
  assert.equal(store.synced.length, 0, 'nothing was stored or withdrawn')
})

test('import: a permission failure marks the connection and an unreadable changelog never imports a partial day', async () => {
  const m = atlassian({ worklogIssues: [], activityIssues: [issueJson(1, 'PAY-1', 's', 'PAY')] })
  m.with((url) => /\/changelog$/.test(url.pathname) ? { status: 500 } : undefined)
  const { d, store } = setup(m)
  await connect(d, 'u1')
  await assert.rejects(syncDay(d, { userId: 'u1', date: DATE, timeZone: TZ }), (e: unknown) => e instanceof JiraError && e.code === 'api')
  assert.equal(store.synced.length, 0)

  const m2 = atlassian()
  m2.with((url) => url.pathname.includes('/search/jql') ? { status: 403 } : undefined)
  const b = setup(m2); await connect(b.d, 'u1')
  await assert.rejects(syncDay(b.d, { userId: 'u1', date: DATE, timeZone: TZ }), (e: unknown) => e instanceof JiraError && e.code === 'missing_permission')
  assert.equal(b.store.conn.get('u1')!.status, 'needs_reconnect')
})

test('import: a second request within a few seconds is refused (rate protection)', async () => {
  const m = atlassian()
  const { d, store, clock } = setup(m)
  await connect(d, 'u1')
  await syncDay(d, { userId: 'u1', date: DATE, timeZone: TZ })
  store.conn.get('u1')!.lastSyncedAt = new Date(clock.t.getTime() - 2000)
  await assert.rejects(syncDay(d, { userId: 'u1', date: DATE, timeZone: TZ }), (e: unknown) => e instanceof JiraError && e.code === 'cooldown')
  store.conn.get('u1')!.lastSyncedAt = new Date(clock.t.getTime() - 20_000)
  await syncDay(d, { userId: 'u1', date: DATE, timeZone: TZ })
})

test('import: not connected, or Jira rate limiting, give safe sentences without any token or code', async () => {
  const { d } = setup(atlassian())
  await assert.rejects(syncDay(d, { userId: 'nobody', date: DATE, timeZone: TZ }), (e: unknown) => e instanceof JiraError && e.code === 'revoked')
  for (const code of ['revoked', 'unauthorized', 'missing_permission', 'no_site', 'unsupported', 'too_many', 'cooldown', 'rate_limited', 'network', 'api', 'config'] as const) {
    const x = explainError(new JiraError(code, 'AT-secret-token'))
    assert.ok(x.text.length > 10 && !x.text.includes('secret'))
  }
  assert.equal(explainError(new Error('boom')).reconnect, false)
})
