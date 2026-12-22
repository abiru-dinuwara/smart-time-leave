import test from 'node:test'
import assert from 'node:assert/strict'
import { isPublicPath } from './public-paths'

test('the privacy page opens without a login', () => {
  assert.equal(isPublicPath('/privacy'), true)
})

test('existing public paths are unchanged', () => {
  for (const p of ['/login', '/auth/signout', '/api/cron/reminders', '/feeds/abc123']) assert.equal(isPublicPath(p), true, p)
})

test('everything else stays behind the login, including look-alike paths', () => {
  for (const p of ['/', '/timesheet', '/profile', '/privacy/x', '/privacy-admin', '/terms', '/api/integrations/google-calendar/authorize', '/api/integrations/google-calendar/callback', '/feeds', '/api/cron'])
    assert.equal(isPublicPath(p), false, p)
})
