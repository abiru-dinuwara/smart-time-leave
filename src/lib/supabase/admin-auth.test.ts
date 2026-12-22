// Account-creation integration checks against a local stand-in for the Supabase Auth admin API (update 0012).
// Uses the real installed @supabase/supabase-js. Run with:  npx tsx --test src/lib/supabase/admin-auth.test.ts
import { test } from 'node:test'
import assert from 'node:assert/strict'
import http from 'node:http'
import { createClient } from '@supabase/supabase-js'
import { classifyAuthError } from './admin-config'

type Seen = { method: string; url: string; headers: http.IncomingHttpHeaders; body: string }
function server(reply: (s: Seen) => [number, object]): Promise<{ url: string; seen: Seen[]; close: () => void }> {
  const seen: Seen[] = []
  const srv = http.createServer((req, res) => {
    let body = ''
    req.on('data', (c) => (body += c))
    req.on('end', () => {
      const s = { method: req.method!, url: req.url!, headers: req.headers, body }
      seen.push(s)
      const [code, json] = reply(s)
      res.writeHead(code, { 'content-type': 'application/json' }).end(JSON.stringify(json))
    })
  })
  return new Promise((r) => srv.listen(0, '127.0.0.1', () => r({ url: `http://127.0.0.1:${(srv.address() as { port: number }).port}`, seen, close: () => srv.close() })))
}
const opts = { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } }

for (const key of ['sb_secret_TESTONLY0000', 'x.eyJyb2xlIjoic2VydmljZV9yb2xlIn0.y']) {
  test(`admin.createUser sends the key as apikey + bearer, no cookies (${key.slice(0, 10)}…)`, async () => {
    const s = await server(() => [200, { id: '11111111-1111-1111-1111-111111111111', email: 'new@co.test', aud: 'authenticated', role: 'authenticated', app_metadata: {}, user_metadata: {}, created_at: new Date().toISOString() }])
    const admin = createClient(s.url, key, opts).auth.admin
    const { data, error } = await admin.createUser({ email: 'new@co.test', password: 'a-long-password-1', email_confirm: true, user_metadata: { full_name: 'New' } })
    s.close()
    assert.equal(error, null)
    assert.equal(data.user?.id, '11111111-1111-1111-1111-111111111111')
    const r = s.seen[0]
    assert.equal(r.method, 'POST'); assert.equal(r.url, '/auth/v1/admin/users')
    assert.equal(r.headers['apikey'], key)
    assert.equal(r.headers['authorization'], `Bearer ${key}`)
    assert.equal(r.headers['cookie'], undefined)
    const sent = JSON.parse(r.body)
    assert.equal(sent.email_confirm, true); assert.deepEqual(sent.user_metadata, { full_name: 'New' })
    assert.equal(sent.app_metadata, undefined, 'no role is sent to Auth')
  })
}

const cases: [number, object, string][] = [
  [422, { code: 422, error_code: 'email_exists', msg: 'A user with this email address has already been registered' }, 'duplicate'],
  [422, { code: 422, error_code: 'weak_password', msg: 'Password should be at least 16 characters.', weak_password: { reasons: ['length'] } }, 'weak_password'],
  [400, { code: 400, error_code: 'email_address_invalid', msg: 'Email address "x" is invalid' }, 'invalid_email'],
  [401, { message: 'Invalid API key', hint: 'Double check your Supabase `anon` or `service_role` API key.' }, 'invalid_credentials'],
  [403, { code: 403, error_code: 'not_admin', msg: 'User not allowed' }, 'invalid_credentials'],
  [500, { code: 500, error_code: 'unexpected_failure', msg: 'Database error creating new user' }, 'database_refused'],
  [429, { code: 429, error_code: 'over_request_rate_limit', msg: 'Request rate limit reached' }, 'rate_limited'],
]
for (const [status, body, expected] of cases) {
  test(`real SDK error ${status} ${(body as { error_code?: string }).error_code ?? ''} → ${expected}`, async () => {
    const s = await server(() => [status, body])
    const { error } = await createClient(s.url, 'sb_secret_TESTONLY', opts).auth.admin.createUser({ email: 'a@b.co', password: 'x'.repeat(12) })
    s.close()
    assert.ok(error)
    assert.equal(classifyAuthError(error), expected)
  })
}

test('unreachable host → unreachable', async () => {
  const { error } = await createClient('http://127.0.0.1:1', 'sb_secret_TESTONLY', opts).auth.admin.listUsers({ page: 1, perPage: 1 })
  assert.ok(error)
  assert.equal(classifyAuthError(error), 'unreachable')
})
