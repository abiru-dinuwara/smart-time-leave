import test from 'node:test'
import assert from 'node:assert/strict'
import { meetingsOn } from './ics'

const wrap = (...events: string[]) => `BEGIN:VCALENDAR\r\nVERSION:2.0\r\n${events.map((e) => `BEGIN:VEVENT\r\n${e}\r\nEND:VEVENT`).join('\r\n')}\r\nEND:VCALENDAR\r\n`
const TZ = 'Asia/Colombo' // UTC+5:30

test('UTC meeting is shown in company time', () => {
  const ics = wrap('UID:1\r\nSUMMARY:Sprint planning\r\nDTSTART:20261215T043000Z\r\nDTEND:20261215T053000Z')
  assert.deepEqual(meetingsOn(ics, '2026-12-15', TZ), [{ title: 'Sprint planning', start: '10:00', end: '11:00' }])
  assert.deepEqual(meetingsOn(ics, '2026-12-16', TZ), [])
})

test('TZID meeting converts to company time', () => {
  const ics = wrap('UID:1\r\nSUMMARY:London sync\r\nDTSTART;TZID=Europe/London:20261215T090000\r\nDTEND;TZID=Europe/London:20261215T100000')
  assert.deepEqual(meetingsOn(ics, '2026-12-15', TZ), [{ title: 'London sync', start: '14:30', end: '15:30' }])
})

test('floating and unknown-zone times are treated as company time', () => {
  const ics = wrap('UID:1\r\nSUMMARY:Local\r\nDTSTART:20261215T140000\r\nDTEND:20261215T143000', 'UID:2\r\nSUMMARY:Win\r\nDTSTART;TZID=India Standard Time:20261215T150000\r\nDTEND;TZID=India Standard Time:20261215T160000')
  assert.deepEqual(meetingsOn(ics, '2026-12-15', TZ).map((m) => m.start), ['14:00', '15:00'])
})

test('skips all-day, cancelled and free events', () => {
  const ics = wrap(
    'UID:1\r\nSUMMARY:Holiday\r\nDTSTART;VALUE=DATE:20261215\r\nDTEND;VALUE=DATE:20261216',
    'UID:2\r\nSUMMARY:Cancelled\r\nSTATUS:CANCELLED\r\nDTSTART:20261215T040000Z\r\nDTEND:20261215T050000Z',
    'UID:3\r\nSUMMARY:Focus\r\nTRANSP:TRANSPARENT\r\nDTSTART:20261215T040000Z\r\nDTEND:20261215T050000Z',
  )
  assert.deepEqual(meetingsOn(ics, '2026-12-15', TZ), [])
})

test('weekly repeat with BYDAY, EXDATE and UNTIL', () => {
  const ics = wrap('UID:w\r\nSUMMARY:Stand-up\r\nDTSTART;TZID=Asia/Colombo:20261201T093000\r\nDTEND;TZID=Asia/Colombo:20261201T094500\r\nRRULE:FREQ=WEEKLY;BYDAY=TU,TH;UNTIL=20261217T000000Z\r\nEXDATE;TZID=Asia/Colombo:20261215T093000')
  assert.equal(meetingsOn(ics, '2026-12-08', TZ).length, 1) // Tue
  assert.equal(meetingsOn(ics, '2026-12-09', TZ).length, 0) // Wed
  assert.equal(meetingsOn(ics, '2026-12-15', TZ).length, 0) // excluded
  assert.equal(meetingsOn(ics, '2026-12-17', TZ).length, 0) // after UNTIL
  assert.equal(meetingsOn(ics, '2026-12-03', TZ)[0].start, '09:30')
})

test('daily repeat with COUNT', () => {
  const ics = wrap('UID:d\r\nSUMMARY:Daily\r\nDTSTART:20261214T040000Z\r\nDTEND:20261214T041500Z\r\nRRULE:FREQ=DAILY;COUNT=3')
  assert.equal(meetingsOn(ics, '2026-12-16', TZ).length, 1) // 3rd
  assert.equal(meetingsOn(ics, '2026-12-17', TZ).length, 0) // 4th
})

test('a moved occurrence replaces the repeating one', () => {
  const ics = wrap(
    'UID:m\r\nSUMMARY:Review\r\nDTSTART:20261208T040000Z\r\nDTEND:20261208T050000Z\r\nRRULE:FREQ=WEEKLY',
    'UID:m\r\nSUMMARY:Review (moved)\r\nRECURRENCE-ID:20261215T040000Z\r\nDTSTART:20261215T080000Z\r\nDTEND:20261215T090000Z',
  )
  assert.deepEqual(meetingsOn(ics, '2026-12-15', TZ), [{ title: 'Review (moved)', start: '13:30', end: '14:30' }])
})

test('folded lines, escapes, and an overnight meeting clipped to the day', () => {
  const ics = wrap('UID:1\r\nSUMMARY:Long\\, title that is\r\n  folded\r\nDTSTART:20261215T170000Z\r\nDTEND:20261215T200000Z')
  const [m] = meetingsOn(ics, '2026-12-15', TZ)
  assert.equal(m.title, 'Long, title that is folded')
  assert.equal(m.start, '22:30')
  assert.equal(m.end, '23:59') // ends 01:30 next day in Colombo
})

test('garbage input gives no meetings', () => {
  assert.deepEqual(meetingsOn('hello', '2026-12-15', TZ), [])
  assert.deepEqual(meetingsOn(wrap('SUMMARY:No start'), '2026-12-15', TZ), [])
})
