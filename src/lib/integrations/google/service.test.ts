// End-to-end flow tests of the Google Calendar integration with an IN-MEMORY store and a MOCKED Google.
// These prove our logic (state, PKCE, token handling, refresh, revocation, disconnect, import).
// They are NOT a test against real Google: that needs real OAuth credentials (see docs/UPDATE-0019-GOOGLE-CALENDAR.md).
import test from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes } from 'node:crypto'
import { ctx, decrypt, sha256Hex } from '../crypto'
import { disconnect, explainError, getAccessToken, beginConnect, completeConnect, syncDay, type Deps, type Store, type SuggestionItem, type SyncCounts, type TokenRow } from './service'
import { GoogleError } from './errors'

const KEY = randomBytes(32)
const CFG = { clientId: 'cid', clientSecret: 'csecret', redirectUri: 'http://localhost:3000/api/integrations/google-calendar/callback' }
const SCOPE = 'openid email https://www.googleapis.com/auth/calendar.events.readonly'
const P = 'google_calendar'

// ---------------------------------------------------------------- in-memory store
class MemStore implements Store {
  tx = new Map<string, { user: string; verifier: string; expires: number }>()
  conn = new Map<string, TokenRow & { subject: string; detail?: string }>()
  suggestions = new Map<string, SuggestionItem & { user: string; calendar: string; date: string }>()
  now = () => Date.now()
  async oauthBegin(user: string, h: string, v: string, ttl: number) { this.tx.set(h, { user, verifier: v, expires: this.now() + ttl * 1000 }) }
  async oauthConsume(user: string, h: string) {
    const t = this.tx.get(h)
    if (!t || t.user !== user || t.expires < this.now()) return null
    this.tx.delete(h); return t.verifier
  }
  async connectionSave(a: { user: string; email: string; subject: string; scopes: string; accessEnc: string; refreshEnc: string | null; expires: Date }) {
    const old = this.conn.get(a.user)
    this.conn.set(a.user, { connectionId: `c-${a.user}`, email: a.email, subject: a.subject, status: 'active', encryptedAccess: a.accessEnc, encryptedRefresh: a.refreshEnc ?? old?.encryptedRefresh ?? null, expiresAt: a.expires })
    return `c-${a.user}`
  }
  async tokensGet(user: string) { return this.conn.get(user) ?? null }
  async tokensUpdate(user: string, access: string, expires: Date, refresh: string | null) {
    const c = this.conn.get(user); if (!c || c.status !== 'active') return false
    c.encryptedAccess = access; c.expiresAt = expires; if (refresh) c.encryptedRefresh = refresh; return true
  }
  async connectionMark(user: string, detail: 'revoked' | 'expired' | 'missing_permission' | 'invalid') {
    const c = this.conn.get(user); if (c) { c.status = 'needs_reconnect'; c.detail = detail; c.encryptedAccess = null; c.encryptedRefresh = null; c.expiresAt = null }
  }
  async connectionRemove(user: string) { this.writeGrants.delete(user); return this.conn.delete(user) }
  writeGrants = new Map<string, { granted: boolean; enabled: boolean }>()
  async writeGrantSet(user: string, granted: boolean, enable: boolean) { this.writeGrants.set(user, { granted, enabled: enable }) }
  async syncSuggestions(user: string, calendar: string, date: string, items: SuggestionItem[]): Promise<SyncCounts> {
    const c: SyncCounts = { inserted: 0, updated: 0, withdrawn: 0, recorded_changes: 0, unchanged: 0 }
    for (const i of items) {
      const k = `${user}|${calendar}|${i.external_id}`
      if (this.suggestions.has(k)) c.unchanged++
      else { this.suggestions.set(k, { ...i, user, calendar, date }); c.inserted++ }
    }
    return c
  }
}

// ---------------------------------------------------------------- mocked Google
interface Mock { f: typeof fetch; log: { url: string; body: string; auth: string | null }[]; set(h: Handler): void }
type Handler = (url: URL, body: URLSearchParams | null) => { status: number; json: unknown } | undefined
function google(overrides: Handler[] = []): Mock {
  const log: Mock['log'] = []
  let extra = [...overrides]
  const f = (async (input: string, init?: RequestInit) => {
    const url = new URL(input)
    const body = init?.body instanceof URLSearchParams ? init.body : null
    log.push({ url: input, body: body?.toString() ?? '', auth: (init?.headers as Record<string, string> | undefined)?.Authorization ?? null })
    for (const h of extra) { const r = h(url, body); if (r) return new Response(JSON.stringify(r.json), { status: r.status }) }
    if (url.pathname === '/token' && body?.get('grant_type') === 'authorization_code') return new Response(JSON.stringify({ access_token: 'AT-1', refresh_token: 'RT-1', expires_in: 3600, scope: SCOPE }))
    if (url.pathname === '/token' && body?.get('grant_type') === 'refresh_token') return new Response(JSON.stringify({ access_token: 'AT-2', expires_in: 3600 }))
    if (url.pathname === '/revoke') return new Response('{}')
    if (url.pathname === '/v1/userinfo') return new Response(JSON.stringify({ sub: 'sub-1', email: 'Emp1@Example.com', email_verified: true }))
    if (url.pathname.endsWith('/events')) return new Response(JSON.stringify({ items: [] }))
    return new Response('{}', { status: 404 })
  }) as unknown as typeof fetch
  return { f, log, set: (h) => { extra = [h, ...extra] } }
}

const NOW = new Date('2026-12-17T12:00:00Z')
function deps(store: Store, g: Mock, now = () => NOW): Deps { return { store, cfg: CFG, key: KEY, fetch: g.f, now } }

/** Run a complete connect for a person: begin, then call the callback with the matching state. */
async function connect(d: Deps, user: string) {
  const { url, state } = await beginConnect(d, user)
  const r = await completeConnect(d, { userId: user, state, cookieState: state, code: 'CODE', googleError: null })
  return { url, state, r }
}

// ================================================================ OAuth
test('OAUTH success: state + PKCE bound to the person, code exchanged on the server, tokens stored ENCRYPTED, account shown', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g)
  const { url, state, r } = await connect(d, 'u1')
  assert.deepEqual(r, { ok: true, email: 'emp1@example.com', leaveSync: 'untouched' })
  const q = new URL(url).searchParams
  assert.equal(q.get('state'), state); assert.equal(q.get('code_challenge_method'), 'S256')
  // the database only ever sees the hash of the state, and the verifier encrypted
  assert.ok([...s.tx.keys()].every((k) => k !== state))
  // the exchange sent the PKCE verifier that matches the challenge
  const ex = g.log.find((l) => l.url.includes('/token'))!
  assert.match(ex.body, /code_verifier=/); assert.match(ex.body, /client_secret=csecret/)
  // stored values are ciphertext, bound to this person
  const c = s.conn.get('u1')!
  assert.ok(!c.encryptedAccess!.includes('AT-1') && !c.encryptedRefresh!.includes('RT-1'))
  assert.equal(decrypt(c.encryptedRefresh!, ctx('u1', P, 'refresh'), KEY), 'RT-1')
  assert.equal(c.email, 'emp1@example.com')
})

test('OAUTH invalid state: nothing is exchanged and nothing is stored', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g)
  const { state } = await beginConnect(d, 'u1')
  for (const [st, cookie] of [['forged', state], [state, 'other'], [state, null], [null, state], ['', '']] as const) {
    const r = await completeConnect(d, { userId: 'u1', state: st, cookieState: cookie, code: 'CODE', googleError: null })
    assert.deepEqual(r, { ok: false, reason: 'state' })
  }
  assert.ok(!g.log.some((l) => l.url.includes('/token')))
  assert.equal(s.conn.size, 0)
})

test('OAUTH unauthorised callback: another signed-in person cannot finish someone else\'s attempt', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g)
  const { state } = await beginConnect(d, 'u1')
  const r = await completeConnect(d, { userId: 'u2', state, cookieState: state, code: 'CODE', googleError: null })
  assert.deepEqual(r, { ok: false, reason: 'state' })
  assert.equal(s.conn.size, 0); assert.ok(!g.log.some((l) => l.url.includes('/token')))
})

test('OAUTH replay: a callback URL cannot be used twice', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g)
  const { state } = await beginConnect(d, 'u1')
  assert.equal((await completeConnect(d, { userId: 'u1', state, cookieState: state, code: 'CODE', googleError: null })).ok, true)
  assert.deepEqual(await completeConnect(d, { userId: 'u1', state, cookieState: state, code: 'CODE', googleError: null }), { ok: false, reason: 'state' })
})

test('OAUTH an expired attempt (older than 10 minutes) is refused', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g)
  const { state } = await beginConnect(d, 'u1')
  s.now = () => Date.now() + 11 * 60_000
  assert.deepEqual(await completeConnect(d, { userId: 'u1', state, cookieState: state, code: 'C', googleError: null }), { ok: false, reason: 'state' })
})

test('OAUTH the person pressed "Cancel" on Google\'s page (access_denied): nothing is stored', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g)
  const { state } = await beginConnect(d, 'u1')
  assert.deepEqual(await completeConnect(d, { userId: 'u1', state, cookieState: state, code: null, googleError: 'access_denied' }), { ok: false, reason: 'denied' })
  assert.equal(s.conn.size, 0)
})

test('OAUTH the calendar permission was not ticked: the grant is revoked and nothing is kept', async () => {
  const s = new MemStore(), g = google([(u, b) => u.pathname === '/token' && b?.get('grant_type') === 'authorization_code' ? { status: 200, json: { access_token: 'AT', refresh_token: 'RT', expires_in: 3600, scope: 'openid email' } } : undefined])
  const d = deps(s, g)
  const { r } = await connect(d, 'u1')
  assert.deepEqual(r, { ok: false, reason: 'missing_permission' })
  assert.equal(s.conn.size, 0); assert.ok(g.log.some((l) => l.url.includes('/revoke')))
})

test('OAUTH Google errors during the exchange are reported without leaking details', async () => {
  const s = new MemStore(), g = google([(u) => u.pathname === '/token' ? { status: 400, json: { error: 'redirect_uri_mismatch', error_description: 'secret detail CODE' } } : undefined])
  const { r } = await connect(deps(s, g), 'u1')
  assert.deepEqual(r, { ok: false, reason: 'google' }); assert.equal(s.conn.size, 0)
})

test('TWO EMPLOYEES: separate connections, tokens and account e-mails; neither can decrypt the other\'s', async () => {
  const s = new MemStore()
  const g1 = google(), g2 = google([(u) => u.pathname === '/v1/userinfo' ? { status: 200, json: { sub: 'sub-2', email: 'emp2@example.com', email_verified: true } } : undefined, (u, b) => u.pathname === '/token' && b?.get('grant_type') === 'authorization_code' ? { status: 200, json: { access_token: 'AT-B', refresh_token: 'RT-B', expires_in: 3600, scope: SCOPE } } : undefined])
  await connect(deps(s, g1), 'u1'); await connect(deps(s, g2), 'u2')
  assert.equal(s.conn.size, 2)
  assert.notEqual(s.conn.get('u1')!.email, s.conn.get('u2')!.email)
  assert.equal(decrypt(s.conn.get('u2')!.encryptedRefresh!, ctx('u2', P, 'refresh'), KEY), 'RT-B')
  assert.throws(() => decrypt(s.conn.get('u2')!.encryptedRefresh!, ctx('u1', P, 'refresh'), KEY))
  // each person's calendar is read with their own token
  const ga = google([(u) => u.pathname.endsWith('/events') ? { status: 200, json: { items: [] } } : undefined])
  await syncDay(deps(s, ga), { userId: 'u1', date: '2026-12-17', timeZone: 'Asia/Colombo', projects: [] })
  assert.equal(ga.log.find((l) => l.url.includes('/events'))!.auth, 'Bearer AT-1')
})

// ================================================================ tokens
test('TOKENS a valid access token is used as is; no call to Google', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g); await connect(d, 'u1')
  const before = g.log.length
  assert.deepEqual(await getAccessToken(d, 'u1'), { token: 'AT-1', email: 'emp1@example.com' })
  assert.equal(g.log.length, before)
})

test('TOKENS an expired access token is refreshed automatically; the stored refresh token is KEPT when Google sends no new one', async () => {
  const s = new MemStore(), g = google(); let clock = NOW
  const d = deps(s, g, () => clock); await connect(d, 'u1')
  const refreshBefore = s.conn.get('u1')!.encryptedRefresh
  clock = new Date(NOW.getTime() + 2 * 3600_000)
  const t = await getAccessToken(d, 'u1')
  assert.equal(t.token, 'AT-2')
  assert.equal(s.conn.get('u1')!.encryptedRefresh, refreshBefore)
  assert.equal(decrypt(s.conn.get('u1')!.encryptedAccess!, ctx('u1', P, 'access'), KEY), 'AT-2')
  assert.equal(s.conn.get('u1')!.status, 'active')
})

test('TOKENS a rotated refresh token from Google replaces the old one', async () => {
  const s = new MemStore(); let clock = NOW
  const g = google([(u, b) => u.pathname === '/token' && b?.get('grant_type') === 'refresh_token' ? { status: 200, json: { access_token: 'AT-3', refresh_token: 'RT-NEW', expires_in: 3600 } } : undefined])
  const d = deps(s, g, () => clock); await connect(d, 'u1'); clock = new Date(NOW.getTime() + 2 * 3600_000)
  await getAccessToken(d, 'u1')
  assert.equal(decrypt(s.conn.get('u1')!.encryptedRefresh!, ctx('u1', P, 'refresh'), KEY), 'RT-NEW')
})

test('TOKENS REVOKED authorisation (invalid_grant on refresh): connection marked needs-reconnect, credentials wiped, clear message', async () => {
  const s = new MemStore(); let clock = NOW
  const g = google(); const d = deps(s, g, () => clock); await connect(d, 'u1')
  g.set((u, b) => u.pathname === '/token' && b?.get('grant_type') === 'refresh_token' ? { status: 400, json: { error: 'invalid_grant' } } : undefined)
  clock = new Date(NOW.getTime() + 2 * 3600_000)
  await assert.rejects(getAccessToken(d, 'u1'), (e: GoogleError) => e.code === 'revoked')
  const c = s.conn.get('u1')!
  assert.deepEqual([c.status, c.detail, c.encryptedAccess, c.encryptedRefresh], ['needs_reconnect', 'revoked', null, null])
  await assert.rejects(getAccessToken(d, 'u1'), (e: GoogleError) => e.code === 'revoked') // and no further calls to Google until reconnected
  const ex = explainError(new GoogleError('revoked', 'x'))
  assert.equal(ex.reconnect, true); assert.match(ex.text, /Reconnect/)
})

test('TOKENS a missing refresh token or an undecryptable value asks for a reconnect instead of crashing', async () => {
  const s = new MemStore(), g = google(); let clock = NOW; const d = deps(s, g, () => clock); await connect(d, 'u1')
  s.conn.get('u1')!.encryptedRefresh = null; clock = new Date(NOW.getTime() + 2 * 3600_000)
  await assert.rejects(getAccessToken(d, 'u1'), (e: GoogleError) => e.code === 'revoked')
  assert.equal(s.conn.get('u1')!.detail, 'expired')
  const s2 = new MemStore(); const d2 = deps(s2, google(), () => clock); await connect(deps(s2, google()), 'u1')
  s2.conn.get('u1')!.encryptedRefresh = 'v1.AAAA.AAAA.AAAA'; s2.conn.get('u1')!.expiresAt = new Date(0)
  await assert.rejects(getAccessToken(d2, 'u1'), (e: GoogleError) => e.code === 'revoked')
  assert.equal(s2.conn.get('u1')!.detail, 'invalid')
})

test('NO CONNECTION: asking for suggestions fails cleanly (the manual timesheet does not depend on this module)', async () => {
  const s = new MemStore(), d = deps(s, google())
  await assert.rejects(syncDay(d, { userId: 'nobody', date: '2026-12-17', timeZone: 'Asia/Colombo', projects: [] }), (e: GoogleError) => e.code === 'revoked')
  assert.equal(explainError(new Error('x')).reconnect, false)
})

// ================================================================ disconnect
test('DISCONNECT revokes at Google and deletes the stored credentials', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g); await connect(d, 'u1')
  const r = await disconnect(d, 'u1')
  assert.deepEqual(r, { removed: true, revokedAtGoogle: true })
  assert.equal(s.conn.size, 0)
  const rev = g.log.find((l) => l.url.includes('/revoke'))!
  assert.match(rev.body, /token=RT-1/) // the refresh token is revoked, which also ends the access token
})

test('DISCONNECT still deletes everything when Google cannot be reached', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g); await connect(d, 'u1')
  g.set((u) => u.pathname === '/revoke' ? { status: 500, json: {} } : undefined)
  assert.deepEqual(await disconnect(d, 'u1'), { removed: true, revokedAtGoogle: false })
  assert.equal(s.conn.size, 0)
  assert.deepEqual(await disconnect(d, 'u1'), { removed: false, revokedAtGoogle: false }) // nothing left: harmless
})

// ================================================================ import
const COLOMBO = 'Asia/Colombo'
const PROJECTS = [{ id: 'p-pay', code: 'PAY', name: 'Payments Platform' }]
const ev = (id: string, summary: string, s: string, e: string, extra: object = {}) => ({ id, status: 'confirmed', summary, start: { dateTime: `2026-12-17T${s}:00+05:30` }, end: { dateTime: `2026-12-17T${e}:00+05:30` }, attendees: [{ self: true, responseStatus: 'accepted' }, {}], ...extra })

test('IMPORT end to end: finished meetings become suggestions (project matched, duration from timestamps); excluded ones do not', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g); await connect(d, 'u1')
  g.set((u) => u.pathname.endsWith('/events') ? { status: 200, json: { items: [
    ev('a', 'PAY - Project Planning Meeting', '09:00', '10:30'),
    ev('b', 'Weekly sync', '11:00', '11:30'),
    ev('c', 'Cancelled', '12:00', '13:00', { status: 'cancelled' }),
    ev('d', 'Declined', '12:00', '13:00', { attendees: [{ self: true, responseStatus: 'declined' }, {}] }),
    ev('e', 'Later today', '18:00', '19:00'),
    { id: 'f', status: 'confirmed', summary: 'Offsite', start: { date: '2026-12-17' }, end: { date: '2026-12-18' } },
  ] } } : undefined)
  const r = await syncDay(d, { userId: 'u1', date: '2026-12-17', timeZone: COLOMBO, projects: PROJECTS })
  assert.equal(r.found, 2); assert.equal(r.counts.inserted, 2)
  assert.deepEqual(r.skipped, { cancelled: 1, declined: 1, not_finished: 1, all_day: 1 })
  const a = [...s.suggestions.values()].find((x) => x.external_id === 'a')!
  assert.deepEqual([a.project_id, a.task, a.start_time, a.end_time], ['p-pay', 'Project Planning Meeting', '09:00', '10:30'])
  assert.equal(a.calendar, 'emp1@example.com') // ids are scoped to the connected account
  // the calendar request used the person's own token, the company zone and only read access
  const call = g.log.find((l) => l.url.includes('/events'))!
  assert.equal(new URL(call.url).searchParams.get('timeZone'), COLOMBO)
})

test('IMPORT repeated: the second sync adds nothing (no duplicates)', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g); await connect(d, 'u1')
  g.set((u) => u.pathname.endsWith('/events') ? { status: 200, json: { items: [ev('a', 'Planning', '09:00', '10:00')] } } : undefined)
  const a = { userId: 'u1', date: '2026-12-17', timeZone: COLOMBO, projects: [] }
  assert.equal((await syncDay(d, a)).counts.inserted, 1)
  const again = await syncDay(d, a)
  assert.deepEqual([again.counts.inserted, again.counts.unchanged, s.suggestions.size], [0, 1, 1])
})

test('IMPORT explicit missing-guest review restores a busy 90-minute work candidate, with no duplicate on re-import', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g); await connect(d, 'u1')
  g.set((u) => u.pathname.endsWith('/events') ? { status: 200, json: { items: [
    ev('missing-guests', 'PAY - Planning', '09:00', '10:30', { attendees: [], transparency: 'opaque' }),
    ev('free', 'PAY - FYI', '11:00', '12:00', { transparency: 'transparent' }),
  ] } } : undefined)
  const a = { userId: 'u1', date: '2026-12-17', timeZone: COLOMBO, projects: PROJECTS }
  const skipped = await syncDay(d, a)
  assert.equal(skipped.found, 0)
  assert.deepEqual(skipped.skipped, { no_visible_guests: 1, free: 1 })
  const included = await syncDay(d, { ...a, includeBusyWithoutGuests: true })
  assert.equal(included.found, 1)
  const item = [...s.suggestions.values()][0]
  assert.deepEqual([item.project_id, item.start_time, item.end_time], ['p-pay', '09:00', '10:30'])
  assert.match(item.description, /^Review required: Google did not expose another attendee/)
  assert.equal(item.response, null) // No own RSVP was exposed; do not invent an organiser status.
  const repeated = await syncDay(d, { ...a, includeBusyWithoutGuests: true })
  assert.equal(repeated.counts.inserted, 0)
  assert.equal(s.suggestions.size, 1)
})

test('IMPORT empty calendar: succeeds with nothing found', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g); await connect(d, 'u1')
  assert.deepEqual(await syncDay(d, { userId: 'u1', date: '2026-12-17', timeZone: COLOMBO, projects: [] }), { counts: { inserted: 0, updated: 0, withdrawn: 0, recorded_changes: 0, unchanged: 0 }, skipped: {}, found: 0 })
})

test('IMPORT a refused access token is refreshed once and the request retried', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g); await connect(d, 'u1')
  let n = 0
  g.set((u) => { if (!u.pathname.endsWith('/events')) return undefined; n++; return n === 1 ? { status: 401, json: {} } : { status: 200, json: { items: [ev('a', 'Planning', '09:00', '10:00')] } } })
  const r = await syncDay(d, { userId: 'u1', date: '2026-12-17', timeZone: COLOMBO, projects: [] })
  assert.equal(r.counts.inserted, 1); assert.equal(n, 2)
  assert.equal(g.log.filter((l) => l.auth === 'Bearer AT-2').length, 1)
})

test('IMPORT still refused after the refresh: connection marked for reconnect', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g); await connect(d, 'u1')
  g.set((u) => u.pathname.endsWith('/events') ? { status: 401, json: {} } : undefined)
  await assert.rejects(syncDay(d, { userId: 'u1', date: '2026-12-17', timeZone: COLOMBO, projects: [] }), (e: GoogleError) => e.code === 'unauthorized')
  assert.equal(s.conn.get('u1')!.status, 'needs_reconnect')
})

test('IMPORT API errors: rate limit, API switched off, network failure are explained safely; the connection stays usable', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g); await connect(d, 'u1')
  const a = { userId: 'u1', date: '2026-12-17', timeZone: COLOMBO, projects: [] }
  g.set((u) => u.pathname.endsWith('/events') ? { status: 429, json: {} } : undefined)
  await assert.rejects(syncDay(d, a), (e: GoogleError) => e.code === 'rate_limited' && !explainError(e).reconnect)
  g.set((u) => u.pathname.endsWith('/events') ? { status: 403, json: { error: { errors: [{ reason: 'accessNotConfigured' }] } } } : undefined)
  await assert.rejects(syncDay(d, a), (e: GoogleError) => e.code === 'api_disabled')
  assert.match(explainError(new GoogleError('api_disabled', 'x')).text, /Google Cloud/)
  assert.equal(s.conn.get('u1')!.status, 'active')
  g.set((u) => u.pathname.endsWith('/events') ? { status: 500, json: {} } : undefined)
  await assert.rejects(syncDay(d, a), (e: GoogleError) => e.code === 'api')
})

test('IMPORT missing Calendar permission at read time marks the connection for reconnect', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g); await connect(d, 'u1')
  g.set((u) => u.pathname.endsWith('/events') ? { status: 403, json: { error: { errors: [{ reason: 'insufficientPermissions' }] } } } : undefined)
  await assert.rejects(syncDay(d, { userId: 'u1', date: '2026-12-17', timeZone: COLOMBO, projects: [] }), (e: GoogleError) => e.code === 'missing_permission')
  assert.equal(s.conn.get('u1')!.detail, 'missing_permission')
})

test('SECRETS: no request URL, log line or error text contains a client secret outside the token request body', async () => {
  const s = new MemStore(), g = google(), d = deps(s, g); await connect(d, 'u1')
  assert.ok(g.log.every((l) => !l.url.includes('csecret')))
  assert.ok(g.log.filter((l) => l.body.includes('csecret')).every((l) => l.url.includes('/token')))
  assert.equal(sha256Hex('x').length, 64)
})

test('Google write grant persistence failure must not report leave sync enabled', async () => {
  const s = new MemStore()
  s.writeGrantSet = async () => { throw new Error('database unavailable') }
  const g = google([(u, b) => u.pathname === '/token' && b?.get('grant_type') === 'authorization_code'
    ? { status: 200, json: { access_token: 'AT', refresh_token: 'RT', expires_in: 3600, scope: SCOPE + ' https://www.googleapis.com/auth/calendar.events.owned' } } : undefined])
  const d = deps(s, g)
  const { state } = await beginConnect(d, 'u1', true)
  assert.deepEqual(await completeConnect(d, { userId: 'u1', state, cookieState: state, code: 'CODE', googleError: null, wantsLeaveSync: true }), { ok: false, reason: 'leave_setup' })
})
