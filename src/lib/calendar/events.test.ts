import test from 'node:test'
import assert from 'node:assert/strict'
import { googleCalendarLink, icsFile, leaveEventTitle, outlookCalendarLink } from './events'
import { meetingsOn } from './ics'

const ev = { uid: 'abc', title: 'Out of office: Annual leave', start: '2026-12-28', end: '2026-12-31', note: 'Back on 4 Jan' }

test('Google link uses an exclusive end date', () => {
  const u = new URL(googleCalendarLink(ev))
  assert.equal(u.hostname, 'calendar.google.com')
  assert.equal(u.searchParams.get('dates'), '20261228/20270101')
  assert.equal(u.searchParams.get('text'), ev.title)
})

test('Outlook link is an all-day event with an exclusive end date', () => {
  const u = new URL(outlookCalendarLink(ev))
  assert.equal(u.searchParams.get('allday'), 'true')
  assert.equal(u.searchParams.get('startdt'), '2026-12-28')
  assert.equal(u.searchParams.get('enddt'), '2027-01-01')
})

test('ics file is valid-looking, escaped, folded and CRLF', () => {
  const text = icsFile('My leave', [{ ...ev, title: 'Out of office: Annual leave; with, commas', note: 'x'.repeat(200), tentative: true }], new Date('2026-12-15T10:00:00Z'))
  assert.ok(text.startsWith('BEGIN:VCALENDAR\r\n') && text.endsWith('END:VCALENDAR\r\n'))
  assert.ok(text.includes('DTSTART;VALUE=DATE:20261228'))
  assert.ok(text.includes('DTEND;VALUE=DATE:20270101'))
  assert.ok(text.includes('STATUS:TENTATIVE'))
  assert.ok(text.includes('SUMMARY:Out of office: Annual leave\; with\\, commas'))
  for (const line of text.split('\r\n')) assert.ok(Buffer.byteLength(line) <= 75, line)
})

test('titles', () => {
  assert.equal(leaveEventTitle('Annual leave', 'none'), 'Out of office: Annual leave')
  assert.equal(leaveEventTitle('Sick leave', 'AM', true), 'Out of office: Sick leave (morning) (awaiting approval)')
})

test('all-day events are skipped by the meeting reader (round trip)', () => {
  const text = icsFile('x', [ev])
  assert.deepEqual(meetingsOn(text, '2026-12-29', 'Asia/Colombo'), [])
})
