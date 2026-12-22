// UPDATE 0012 unit checks. Run with:  npx tsx --test src/lib/update-0012.test.ts
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { friendly } from './flash'
import { classifyAuthError, classifyKey, diagnose, normaliseKey, projectRef, scrub, selectKey, statusMessage } from '../supabase/admin-config'

const b64 = (o: object) => Buffer.from(JSON.stringify(o)).toString('base64url')
const jwt = (payload: object) => `${b64({ alg: 'HS256', typ: 'JWT' })}.${b64(payload)}.c2lnbmF0dXJlLXRlc3Q`
const URL_A = 'https://abcdefghijklmnop.supabase.co'
const SECRET = 'sb_secret_TESTONLY0000000000'
const SERVICE_A = jwt({ role: 'service_role', ref: 'abcdefghijklmnop' })
const SERVICE_B = jwt({ role: 'service_role', ref: 'zzzzzzzzzzzzzzzz' })
const ANON = jwt({ role: 'anon', ref: 'abcdefghijklmnop' })
const d = (env: Record<string, string>, publicOk = true) => diagnose(env, publicOk, URL_A)

test('friendly: missing RPC (app deployed before migration)', () => {
  assert.match(friendly('Could not find the function public.add_holiday(p_ack_historical, p_date, p_name, p_reason) in the schema cache'), /database update that has not been applied/)
  assert.match(friendly('function public.remove_holiday(uuid, text, boolean) does not exist'), /database update/)
})
test('friendly: unchanged mappings', () => {
  assert.equal(friendly('new row violates row-level security policy for table "projects"'), 'You are not allowed to do that.')
  assert.equal(friendly('duplicate key value violates unique constraint "projects_code_key"'), 'That already exists.')
  assert.equal(friendly('A historical correction needs a reason.'), 'A historical correction needs a reason.')
})

test('key kinds', () => {
  assert.equal(classifyKey(SECRET).kind, 'secret')
  assert.equal(classifyKey('sb_publishable_TESTONLY').kind, 'publishable')
  assert.deepEqual(classifyKey(SERVICE_A), { kind: 'service_role_jwt', ref: 'abcdefghijklmnop' })
  assert.equal(classifyKey(ANON).kind, 'anon_jwt')
  assert.equal(classifyKey('not-a-key').kind, 'unrecognised')
})

test('paste mistakes are cleaned: quotes, Bearer, whitespace, line breaks', () => {
  assert.deepEqual(normaliseKey(`"${SECRET}"`), { key: SECRET, cleaned: true })
  assert.deepEqual(normaliseKey(`  Bearer ${SECRET}\n`), { key: SECRET, cleaned: true })
  assert.deepEqual(normaliseKey(`'${SERVICE_A.slice(0, 20)}\n${SERVICE_A.slice(20)}'`), { key: SERVICE_A, cleaned: true })
  assert.deepEqual(normaliseKey(SECRET), { key: SECRET, cleaned: false })
  assert.equal(d({ SUPABASE_SERVICE_ROLE_KEY: `"${SECRET}"` }).status, 'ok')
})

test('status: missing / invalid / ok / no public config', () => {
  assert.equal(d({}).status, 'missing')
  assert.equal(d({ SUPABASE_SERVICE_ROLE_KEY: '   ' }).status, 'missing')
  assert.deepEqual(d({ SUPABASE_SERVICE_ROLE_KEY: ' "" ' }).emptyVars, ['SUPABASE_SERVICE_ROLE_KEY'])
  assert.match(statusMessage(d({ SUPABASE_SERVICE_ROLE_KEY: '' })), /exists in this deployment but is EMPTY/)
  assert.match(statusMessage(d({})), /has no SUPABASE_SERVICE_ROLE_KEY or SUPABASE_SECRET_KEY/)
  assert.equal(d({ SUPABASE_SERVICE_ROLE_KEY: 'sb_publishable_TESTONLY' }).status, 'invalid')
  assert.equal(d({ SUPABASE_SERVICE_ROLE_KEY: ANON }).status, 'invalid')
  assert.equal(d({ SUPABASE_SERVICE_ROLE_KEY: 'YOUR-SERVER-ONLY-SECRET-KEY' }).status, 'invalid')
  assert.equal(d({ SUPABASE_SERVICE_ROLE_KEY: SECRET }).status, 'ok')
  assert.equal(d({ SUPABASE_SECRET_KEY: SECRET }).status, 'ok')
  assert.equal(d({ SUPABASE_SERVICE_ROLE_KEY: SECRET }, false).status, 'no_public_config')
})

test('precedence: SERVICE_ROLE_KEY first; falls back to SECRET_KEY only when the first is not a valid key', () => {
  assert.equal(selectKey({ SUPABASE_SERVICE_ROLE_KEY: SERVICE_A, SUPABASE_SECRET_KEY: SECRET })?.name, 'SUPABASE_SERVICE_ROLE_KEY')
  assert.equal(selectKey({ SUPABASE_SERVICE_ROLE_KEY: 'sb_publishable_X', SUPABASE_SECRET_KEY: SECRET })?.name, 'SUPABASE_SECRET_KEY')
  assert.equal(selectKey({ SUPABASE_SERVICE_ROLE_KEY: 'sb_publishable_X' }), null)
  assert.equal(d({ SUPABASE_SERVICE_ROLE_KEY: SERVICE_A, SUPABASE_SECRET_KEY: SECRET }).source, 'SUPABASE_SERVICE_ROLE_KEY')
})

test('project consistency', () => {
  assert.equal(projectRef(URL_A), 'abcdefghijklmnop')
  assert.equal(projectRef('https://auth.example.com'), null)
  assert.equal(d({ SUPABASE_SERVICE_ROLE_KEY: SERVICE_A }).status, 'ok')
  assert.equal(d({ SUPABASE_SERVICE_ROLE_KEY: SERVICE_B }).status, 'project_mismatch')
  assert.equal(d({ SUPABASE_SERVICE_ROLE_KEY: SECRET, SUPABASE_URL: 'https://zzzzzzzzzzzzzzzz.supabase.co' }).status, 'project_mismatch')
  assert.equal(d({ SUPABASE_SERVICE_ROLE_KEY: SECRET, SUPABASE_URL: URL_A + '/' }).status, 'ok')
})

test('near-miss names and NEXT_PUBLIC exposure are reported by NAME only', () => {
  const r = d({ NEXT_PUBLIC_SUPABASE_SERVICE_ROLE_KEY: SECRET, 'SUPABASE_SERVICE_ROLE_KEY ': SECRET, SUPABASE_JWT_SECRET: 'x', PATH: '/bin' })
  assert.equal(r.status, 'missing')
  assert.deepEqual(r.nearMisses, ['NEXT_PUBLIC_SUPABASE_SERVICE_ROLE_KEY', 'SUPABASE_SERVICE_ROLE_KEY '])
  assert.deepEqual(r.publicExposure, ['NEXT_PUBLIC_SUPABASE_SERVICE_ROLE_KEY'])
  const msg = statusMessage(r)
  assert.match(msg, /NEXT_PUBLIC_SUPABASE_SERVICE_ROLE_KEY/)
  assert.ok(!msg.includes(SECRET))
  assert.ok(!JSON.stringify(r).includes(SECRET), 'diagnostics must never contain a key value')
})

test('messages never contain keys', () => {
  for (const env of [{ SUPABASE_SERVICE_ROLE_KEY: 'sb_publishable_TESTONLY' }, { SUPABASE_SERVICE_ROLE_KEY: ANON }, { SUPABASE_SERVICE_ROLE_KEY: SERVICE_B }]) {
    const m = statusMessage(d(env))
    assert.ok(!m.includes('TESTONLY') && !m.includes(ANON) && !m.includes(SERVICE_B))
  }
  assert.equal(scrub(`bad key ${SECRET} and ${SERVICE_A}`), 'bad key [redacted] and [redacted]')
})

test('Supabase Auth errors are classified', () => {
  assert.equal(classifyAuthError({ code: 'email_exists', status: 422, message: 'A user with this email address has already been registered' }), 'duplicate')
  assert.equal(classifyAuthError({ code: 'weak_password', status: 422, message: 'Password should be at least 16 characters.' }), 'weak_password')
  assert.equal(classifyAuthError({ code: 'email_address_invalid', status: 400, message: 'Email address is invalid' }), 'invalid_email')
  assert.equal(classifyAuthError({ status: 401, message: 'Invalid API key' }), 'invalid_credentials')
  assert.equal(classifyAuthError({ code: 'not_admin', status: 403, message: 'User not allowed' }), 'invalid_credentials')
  assert.equal(classifyAuthError({ code: 'unexpected_failure', status: 500, message: 'Database error creating new user' }), 'database_refused')
  assert.equal(classifyAuthError({ status: 429, message: 'Request rate limit reached' }), 'rate_limited')
  assert.equal(classifyAuthError({ name: 'AuthRetryableFetchError', message: 'fetch failed' }), 'unreachable')
  assert.equal(classifyAuthError({ status: 500, message: 'something else' }), 'other')
})

// UPDATE 0013 (BUG-004 follow-up): a database permission error names what was refused
test('friendly: permission denied names the object', () => {
  assert.equal(friendly('permission denied for table leave_policies'), 'You are not allowed to do that (database: permission denied for table leave_policies).')
  assert.equal(friendly('permission denied for function leave_policy_impact'), 'You are not allowed to do that (database: permission denied for function leave_policy_impact).')
})
