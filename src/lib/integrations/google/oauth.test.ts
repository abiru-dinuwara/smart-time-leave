import test from 'node:test'
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { GoogleError } from './errors'
import { buildAuthUrl, exchangeCode, fetchAccount, hasCalendarScope, hasCalendarWriteScope, newPkce, newState, refreshAccessToken, revokeToken } from './oauth'

// MOCKED Google: every response below is a fixture, no network is used.
const cfg = { clientId: 'cid.apps.googleusercontent.com', clientSecret: 'csecret', redirectUri: 'http://localhost:3000/api/integrations/google-calendar/callback' }
const NOW = new Date('2026-12-17T08:00:00Z')

type Call = { url: string; body: URLSearchParams | null; auth: string | null }
function mock(responses: { status: number; json?: unknown }[]) {
  const calls: Call[] = []
  const f = (async (url: string, init?: RequestInit) => {
    calls.push({ url, body: init?.body instanceof URLSearchParams ? init.body : null, auth: (init?.headers as Record<string, string> | undefined)?.Authorization ?? null })
    const r = responses.shift() ?? { status: 500 }
    return new Response(JSON.stringify(r.json ?? {}), { status: r.status })
  }) as unknown as typeof fetch
  return { f, calls }
}

test('state is 32 random bytes and never repeats; PKCE challenge is S256 of the verifier', () => {
  const a = newState(), b = newState()
  assert.notEqual(a, b)
  assert.equal(Buffer.from(a, 'base64url').length, 32)
  const p = newPkce()
  assert.ok(p.verifier.length >= 43 && p.verifier.length <= 128)
  assert.equal(p.challenge, createHash('sha256').update(p.verifier).digest('base64url'))
})

test('authorisation URL: code flow, exact scopes, offline access, state and PKCE, no secret', () => {
  const u = new URL(buildAuthUrl(cfg, 'STATE123', 'CHALLENGE'))
  assert.equal(u.origin + u.pathname, 'https://accounts.google.com/o/oauth2/v2/auth')
  const q = u.searchParams
  assert.equal(q.get('response_type'), 'code')
  assert.equal(q.get('client_id'), cfg.clientId)
  assert.equal(q.get('redirect_uri'), cfg.redirectUri)
  assert.equal(q.get('scope'), 'openid email https://www.googleapis.com/auth/calendar.events.readonly')
  assert.equal(q.get('access_type'), 'offline')
  assert.equal(q.get('prompt'), 'consent')
  assert.equal(q.get('include_granted_scopes'), 'false')
  assert.equal(q.get('state'), 'STATE123')
  assert.equal(q.get('code_challenge'), 'CHALLENGE')
  assert.equal(q.get('code_challenge_method'), 'S256')
  assert.ok(!u.toString().includes(cfg.clientSecret))
})

test('switching on leave sync asks for the narrowest write scope AND keeps what was granted before (update 0022)', () => {
  const u = new URL(buildAuthUrl(cfg, 'S', 'C', true))
  const q = u.searchParams
  assert.equal(q.get('scope'), 'openid email https://www.googleapis.com/auth/calendar.events.readonly https://www.googleapis.com/auth/calendar.events.owned')
  // incremental authorisation: read-only suggestions must survive this second consent
  assert.equal(q.get('include_granted_scopes'), 'true')
  // never the broad scopes
  for (const wide of ['auth/calendar ', 'calendar.events ', 'calendar.readonly']) assert.ok(!`${q.get('scope')} `.includes(wide), wide)
  assert.ok(!u.toString().includes(cfg.clientSecret))
})

test('what Google granted decides what the app may do', () => {
  const read = ['openid', 'email', 'https://www.googleapis.com/auth/calendar.events.readonly']
  assert.equal(hasCalendarScope(read), true)
  assert.equal(hasCalendarWriteScope(read), false)
  assert.equal(hasCalendarWriteScope([...read, 'https://www.googleapis.com/auth/calendar.events.owned']), true)
  // a different, broader scope is not treated as the one we asked for
  assert.equal(hasCalendarWriteScope([...read, 'https://www.googleapis.com/auth/calendar.events']), false)
})

test('code exchange happens on the server with the secret and the PKCE verifier', async () => {
  const m = mock([{ status: 200, json: { access_token: 'AT', refresh_token: 'RT', expires_in: 3599, scope: 'openid email https://www.googleapis.com/auth/calendar.events.readonly' } }])
  const t = await exchangeCode(cfg, 'CODE', 'VERIFIER', m.f, NOW)
  assert.equal(t.accessToken, 'AT'); assert.equal(t.refreshToken, 'RT')
  assert.equal(t.expiresAt.getTime(), NOW.getTime() + 3599_000)
  assert.equal(hasCalendarScope(t.scopes), true)
  const b = m.calls[0].body!
  assert.equal(m.calls[0].url, 'https://oauth2.googleapis.com/token')
  assert.equal(b.get('grant_type'), 'authorization_code'); assert.equal(b.get('code'), 'CODE'); assert.equal(b.get('code_verifier'), 'VERIFIER')
  assert.equal(b.get('client_secret'), 'csecret'); assert.equal(b.get('redirect_uri'), cfg.redirectUri)
})

test('a missing calendar permission is detected', () => {
  assert.equal(hasCalendarScope(['openid', 'email']), false)
})

test('exchange errors never carry the code, secret or Google body', async () => {
  for (const [status, json, want] of [[400, { error: 'invalid_grant', error_description: 'Bad CODE-xyz' }, 'revoked'], [429, {}, 'rate_limited'], [503, {}, 'api'], [400, { error: 'redirect_uri_mismatch' }, 'api']] as const) {
    const m = mock([{ status, json }])
    await assert.rejects(exchangeCode(cfg, 'CODE-xyz', 'V', m.f, NOW), (e: GoogleError) => e.code === want && !/CODE-xyz|csecret/.test(e.message))
  }
  const down = (async () => { throw new Error('ECONNRESET secret') }) as unknown as typeof fetch
  await assert.rejects(exchangeCode(cfg, 'C', 'V', down, NOW), (e: GoogleError) => e.code === 'network' && !e.message.includes('secret'))
})

test('refresh: new access token; no refresh token returned means the caller keeps the old one', async () => {
  const m = mock([{ status: 200, json: { access_token: 'AT2', expires_in: 3600 } }])
  const t = await refreshAccessToken(cfg, 'RT', m.f, NOW)
  assert.equal(t.accessToken, 'AT2'); assert.equal(t.refreshToken, null)
  assert.equal(m.calls[0].body!.get('grant_type'), 'refresh_token'); assert.equal(m.calls[0].body!.get('refresh_token'), 'RT')
})

test('refresh: invalid_grant means the person revoked access', async () => {
  await assert.rejects(refreshAccessToken(cfg, 'RT', mock([{ status: 400, json: { error: 'invalid_grant' } }]).f, NOW), (e: GoogleError) => e.code === 'revoked')
  await assert.rejects(refreshAccessToken(cfg, 'RT', mock([{ status: 401, json: { error: 'invalid_token' } }]).f, NOW), (e: GoogleError) => e.code === 'revoked')
})

test('a malformed token response is refused', async () => {
  await assert.rejects(refreshAccessToken(cfg, 'RT', mock([{ status: 200, json: { access_token: '', expires_in: 3600 } }]).f, NOW), (e: GoogleError) => e.code === 'api')
  await assert.rejects(refreshAccessToken(cfg, 'RT', mock([{ status: 200, json: { access_token: 'x', expires_in: 'soon' } }]).f, NOW), (e: GoogleError) => e.code === 'api')
})

test('revocation is best effort and never throws', async () => {
  assert.equal(await revokeToken('RT', mock([{ status: 200 }]).f), true)
  assert.equal(await revokeToken('RT', mock([{ status: 400 }]).f), false)
  assert.equal(await revokeToken('RT', (async () => { throw new Error('x') }) as unknown as typeof fetch), false)
})

test('account lookup: verified email lower-cased; refusals mapped', async () => {
  const ok = mock([{ status: 200, json: { sub: '123', email: 'Emp@Example.COM', email_verified: true } }])
  assert.deepEqual(await fetchAccount('AT', ok.f), { subject: '123', email: 'emp@example.com' })
  assert.equal(ok.calls[0].auth, 'Bearer AT')
  await assert.rejects(fetchAccount('AT', mock([{ status: 401 }]).f), (e: GoogleError) => e.code === 'unauthorized')
  await assert.rejects(fetchAccount('AT', mock([{ status: 200, json: { sub: '1', email: 'a@b.c', email_verified: false } }]).f), (e: GoogleError) => e.code === 'api')
  await assert.rejects(fetchAccount('AT', mock([{ status: 200, json: {} }]).f), (e: GoogleError) => e.code === 'api')
})
