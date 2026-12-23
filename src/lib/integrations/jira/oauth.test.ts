import test from 'node:test'
import assert from 'node:assert/strict'
import { JiraError } from './errors'
import { buildAuthUrl, exchangeCode, fetchAccount, fetchSites, hasWorkScope, newState, refreshAccessToken } from './oauth'

// MOCKED Atlassian: every response below is a fixture, no network is used. These tests do not prove that real OAuth works.
const cfg = { clientId: 'cid', clientSecret: 'csecret', redirectUri: 'http://localhost:3000/api/integrations/jira/callback' }
const NOW = new Date('2026-12-17T08:00:00Z')
const SITE = '1324a887-45db-1bf4-1e99-ef0ff456d421'

type Call = { url: string; method: string; body: Record<string, string> | null; auth: string | null; contentType: string | null }
function mock(responses: { status: number; json?: unknown }[]) {
  const calls: Call[] = []
  const f = (async (url: string, init?: RequestInit) => {
    const h = (init?.headers ?? {}) as Record<string, string>
    calls.push({ url, method: init?.method ?? 'GET', body: typeof init?.body === 'string' ? JSON.parse(init.body) : null, auth: h.Authorization ?? null, contentType: h['Content-Type'] ?? null })
    const r = responses.shift() ?? { status: 500 }
    return new Response(JSON.stringify(r.json ?? {}), { status: r.status })
  }) as unknown as typeof fetch
  return { f, calls }
}

test('the authorisation address follows the documented Atlassian 3LO parameters', () => {
  const u = new URL(buildAuthUrl(cfg, 'STATE123'))
  assert.equal(`${u.origin}${u.pathname}`, 'https://auth.atlassian.com/authorize')
  assert.equal(u.searchParams.get('audience'), 'api.atlassian.com')
  assert.equal(u.searchParams.get('client_id'), 'cid')
  assert.equal(u.searchParams.get('response_type'), 'code')
  assert.equal(u.searchParams.get('prompt'), 'consent')
  assert.equal(u.searchParams.get('state'), 'STATE123')
  assert.equal(u.searchParams.get('redirect_uri'), cfg.redirectUri)
  assert.equal(u.searchParams.get('scope'), 'read:jira-work read:jira-user read:me offline_access')
  assert.ok(!buildAuthUrl(cfg, 's').includes('csecret'), 'the client secret is never in the address')
})

test('state is 32 random bytes and never repeats', () => {
  const a = newState(), b = newState()
  assert.notEqual(a, b)
  assert.equal(Buffer.from(a, 'base64url').length, 32)
})

test('the code is exchanged server-side with a JSON body', async () => {
  const m = mock([{ status: 200, json: { access_token: 'AT', refresh_token: 'RT', expires_in: 3600, scope: 'read:jira-work offline_access' } }])
  const t = await exchangeCode(cfg, 'CODE', m.f, NOW)
  assert.equal(t.accessToken, 'AT'); assert.equal(t.refreshToken, 'RT')
  assert.equal(t.expiresAt.getTime(), NOW.getTime() + 3600_000)
  assert.deepEqual(t.scopes, ['read:jira-work', 'offline_access'])
  assert.equal(m.calls[0].url, 'https://auth.atlassian.com/oauth/token')
  assert.equal(m.calls[0].method, 'POST')
  assert.equal(m.calls[0].contentType, 'application/json')
  assert.deepEqual(m.calls[0].body, { grant_type: 'authorization_code', client_id: 'cid', client_secret: 'csecret', code: 'CODE', redirect_uri: cfg.redirectUri })
})

test('a refused or expired code is reported without echoing anything', async () => {
  await assert.rejects(exchangeCode(cfg, 'bad', mock([{ status: 403, json: { error: 'invalid_grant', error_description: 'secret detail' } }]).f, NOW), (e: unknown) => e instanceof JiraError && e.code === 'revoked' && !e.message.includes('secret detail'))
  await assert.rejects(exchangeCode(cfg, 'bad', mock([{ status: 429 }]).f, NOW), (e: unknown) => e instanceof JiraError && e.code === 'rate_limited')
  await assert.rejects(exchangeCode(cfg, 'bad', mock([{ status: 503 }]).f, NOW), (e: unknown) => e instanceof JiraError && e.code === 'api')
  await assert.rejects(exchangeCode(cfg, 'x', mock([{ status: 200, json: { nothing: true } }]).f, NOW), (e: unknown) => e instanceof JiraError && e.code === 'api')
})

test('a network failure is a network error', async () => {
  const f = (async () => { throw new TypeError('fetch failed') }) as unknown as typeof fetch
  await assert.rejects(exchangeCode(cfg, 'x', f, NOW), (e: unknown) => e instanceof JiraError && e.code === 'network')
})

test('refresh returns the NEW rotating refresh token', async () => {
  const m = mock([{ status: 200, json: { access_token: 'AT2', refresh_token: 'RT2', expires_in: 3600, scope: 'read:jira-work' } }])
  const t = await refreshAccessToken(cfg, 'RT1', m.f, NOW)
  assert.equal(t.accessToken, 'AT2'); assert.equal(t.refreshToken, 'RT2')
  assert.deepEqual(m.calls[0].body, { grant_type: 'refresh_token', client_id: 'cid', client_secret: 'csecret', refresh_token: 'RT1' })
})

test('a refresh Atlassian refuses (invalid_grant, HTTP 403) means access is gone: reconnect', async () => {
  await assert.rejects(refreshAccessToken(cfg, 'old', mock([{ status: 403, json: { error: 'invalid_grant' } }]).f, NOW), (e: unknown) => e instanceof JiraError && e.code === 'revoked')
  await assert.rejects(refreshAccessToken(cfg, 'old', mock([{ status: 401, json: {} }]).f, NOW), (e: unknown) => e instanceof JiraError && e.code === 'revoked')
  await assert.rejects(refreshAccessToken(cfg, 'old', mock([{ status: 500 }]).f, NOW), (e: unknown) => e instanceof JiraError && e.code === 'api')
})

test('the connected account comes from /me; a hidden e-mail falls back to the account id', async () => {
  const m = mock([{ status: 200, json: { account_id: 'acc-1', email: 'Emp@Corp.Test', name: 'Emp One' } }])
  const a = await fetchAccount('AT', m.f)
  assert.deepEqual(a, { accountId: 'acc-1', email: 'emp@corp.test', name: 'Emp One' })
  assert.equal(m.calls[0].url, 'https://api.atlassian.com/me'); assert.equal(m.calls[0].auth, 'Bearer AT')
  const hidden = await fetchAccount('AT', mock([{ status: 200, json: { account_id: 'ABC123' } }]).f)
  assert.equal(hidden.email, 'abc123')
  await assert.rejects(fetchAccount('AT', mock([{ status: 200, json: {} }]).f), (e: unknown) => e instanceof JiraError && e.code === 'api')
  await assert.rejects(fetchAccount('AT', mock([{ status: 401 }]).f), (e: unknown) => e instanceof JiraError && e.code === 'unauthorized')
})

test('only Jira sites are listed, without duplicates, and other Atlassian products are left out', async () => {
  const m = mock([{ status: 200, json: [
    { id: SITE, name: 'Corp', url: 'https://corp.atlassian.net', scopes: ['read:jira-work', 'read:jira-user'] },
    { id: SITE, name: 'Corp again', url: 'https://corp.atlassian.net', scopes: ['read:jira-work'] },
    { id: '2324a887-45db-1bf4-1e99-ef0ff456d421', name: 'Docs', url: 'https://docs.atlassian.net', scopes: ['read:confluence-content.all'] },
    { id: 'not-an-id', name: 'x', url: 'x', scopes: ['read:jira-work'] },
  ] }])
  const sites = await fetchSites('AT', m.f)
  assert.deepEqual(sites, [{ id: SITE, name: 'Corp', url: 'https://corp.atlassian.net' }])
  assert.equal(m.calls[0].url, 'https://api.atlassian.com/oauth/token/accessible-resources')
  await assert.rejects(fetchSites('AT', mock([{ status: 200, json: { not: 'a list' } }]).f), (e: unknown) => e instanceof JiraError)
})

test('the work scope check', () => {
  assert.equal(hasWorkScope(['read:jira-work']), true)
  assert.equal(hasWorkScope(['read:me', 'offline_access']), false)
})
