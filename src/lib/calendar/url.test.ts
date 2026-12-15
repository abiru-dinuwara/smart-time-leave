import test from 'node:test'
import assert from 'node:assert/strict'
import { cleanCalendarUrl, isBlockedAddress } from './url'

test('accepts https and webcal addresses', () => {
  assert.deepEqual(cleanCalendarUrl(' webcal://calendar.google.com/calendar/ical/x/private-abc/basic.ics '), { ok: true, url: 'https://calendar.google.com/calendar/ical/x/private-abc/basic.ics' })
  assert.equal(cleanCalendarUrl('https://outlook.office365.com/owa/calendar/a/b/calendar.ics').ok, true)
})

test('refuses http, junk, credentials, odd ports and private places', () => {
  for (const bad of ['http://example.com/a.ics', 'hello', 'file:///etc/passwd', 'https://u:p@example.com/a.ics', 'https://example.com:8443/a.ics',
    'https://localhost/a.ics', 'https://127.0.0.1/a.ics', 'https://10.0.0.5/a.ics', 'https://192.168.1.1/a.ics', 'https://169.254.169.254/latest', 'https://[::1]/a.ics', 'https://intranet/a.ics', 'https://x.internal/a.ics'])
    assert.equal(cleanCalendarUrl(bad).ok, false, bad)
})

test('blocked address ranges', () => {
  for (const ip of ['0.0.0.0', '127.0.0.1', '10.1.2.3', '172.16.0.1', '172.31.255.255', '192.168.0.1', '169.254.1.1', '100.64.0.1', '::1', 'fd00::1', 'fe80::1', '::ffff:10.0.0.1'])
    assert.equal(isBlockedAddress(ip), true, ip)
  for (const ip of ['8.8.8.8', '142.250.80.46', '172.32.0.1', '2607:f8b0:4004::1'])
    assert.equal(isBlockedAddress(ip), false, ip)
})
