// UPDATE 0012 unit checks. Run with:  npx tsx --test src/lib/update-0012.test.ts
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { friendly } from './flash'

test('friendly: missing RPC (app deployed before migration)', () => {
  assert.match(friendly('Could not find the function public.add_holiday(p_ack_historical, p_date, p_name, p_reason) in the schema cache'), /database update that has not been applied/)
  assert.match(friendly('function public.remove_holiday(uuid, text, boolean) does not exist'), /database update/)
})
test('friendly: unchanged mappings', () => {
  assert.equal(friendly('new row violates row-level security policy for table "projects"'), 'You are not allowed to do that.')
  assert.equal(friendly('duplicate key value violates unique constraint "projects_code_key"'), 'That already exists.')
  assert.equal(friendly('A historical correction needs a reason.'), 'A historical correction needs a reason.')
})
test('adminAuthStatus: missing / invalid / ok, never returns the key', async () => {
  process.env.NEXT_PUBLIC_SUPABASE_URL = 'https://abcdefgh.supabase.co'
  process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY = 'sb_publishable_TESTONLY'
  const m = await import('./supabase/admin')
  delete process.env.SUPABASE_SERVICE_ROLE_KEY; delete process.env.SUPABASE_SECRET_KEY
  assert.equal(m.adminAuthStatus(), 'missing')
  process.env.SUPABASE_SERVICE_ROLE_KEY = 'sb_publishable_TESTONLY'
  assert.equal(m.adminAuthStatus(), 'invalid')
  assert.ok(!m.adminAuthMessage('invalid').includes('sb_publishable_TESTONLY'))
  process.env.SUPABASE_SERVICE_ROLE_KEY = 'sb_secret_TESTONLY'
  assert.equal(m.adminAuthStatus(), 'ok')
  assert.equal(m.adminAuthConfigured(), true)
  const anonJwt = 'x.' + Buffer.from(JSON.stringify({ role: 'anon' })).toString('base64url') + '.y'
  process.env.SUPABASE_SERVICE_ROLE_KEY = anonJwt
  assert.equal(m.adminAuthStatus(), 'invalid')
})
