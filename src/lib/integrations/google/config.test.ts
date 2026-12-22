import test from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes } from 'node:crypto'
import { CALENDAR_SCOPE, GOOGLE_CALLBACK_PATH, GOOGLE_SCOPES, googleConfigStatus } from './config'

const good = {
  GOOGLE_CLIENT_ID: 'id.apps.googleusercontent.com', GOOGLE_CLIENT_SECRET: 'secret',
  GOOGLE_REDIRECT_URI: `https://app.example.com${GOOGLE_CALLBACK_PATH}`,
  INTEGRATION_TOKEN_ENCRYPTION_KEY: randomBytes(32).toString('base64'), SUPABASE_SERVICE_ROLE_KEY: 'service',
}

test('scopes: read-only calendar events plus identity only; no write scope', () => {
  assert.deepEqual([...GOOGLE_SCOPES], ['openid', 'email', 'https://www.googleapis.com/auth/calendar.events.readonly'])
  assert.equal(CALENDAR_SCOPE, 'https://www.googleapis.com/auth/calendar.events.readonly')
  assert.ok(GOOGLE_SCOPES.every((s) => ['openid', 'email'].includes(s) || s.endsWith('.readonly')))
})

test('a complete configuration is accepted; the callback path is exact', () => {
  const r = googleConfigStatus(good)
  assert.equal(r.ok, true)
  assert.equal(GOOGLE_CALLBACK_PATH, '/api/integrations/google-calendar/callback')
  assert.equal(googleConfigStatus({ ...good, GOOGLE_REDIRECT_URI: `http://localhost:3000${GOOGLE_CALLBACK_PATH}` }).ok, true)
})

test('missing values are reported by NAME only, never by value', () => {
  const r = googleConfigStatus({ GOOGLE_CLIENT_SECRET: 'super-secret-value' })
  assert.equal(r.ok, false)
  if (!r.ok) {
    assert.deepEqual(r.missing, ['GOOGLE_CLIENT_ID', 'GOOGLE_REDIRECT_URI', 'INTEGRATION_TOKEN_ENCRYPTION_KEY', 'SUPABASE_SERVICE_ROLE_KEY'])
    assert.ok(!JSON.stringify(r).includes('super-secret-value'))
  }
  assert.equal(googleConfigStatus({ ...good, SUPABASE_SERVICE_ROLE_KEY: undefined, SUPABASE_SECRET_KEY: 'new-style' }).ok, true)
  assert.equal(googleConfigStatus({ ...good, INTEGRATION_TOKEN_ENCRYPTION_KEY: 'too-short' }).ok, false)
})

test('redirect URI problems: http outside localhost, wrong path, query string, nonsense', () => {
  for (const uri of ['http://app.example.com' + GOOGLE_CALLBACK_PATH, 'https://app.example.com/callback', `https://app.example.com${GOOGLE_CALLBACK_PATH}?x=1`, 'not a url', `https://app.example.com${GOOGLE_CALLBACK_PATH}/`]) {
    const r = googleConfigStatus({ ...good, GOOGLE_REDIRECT_URI: uri })
    assert.equal(r.ok, false, uri)
    if (!r.ok) assert.ok(r.problem, uri)
  }
})
