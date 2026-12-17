import test from 'node:test'
import assert from 'node:assert/strict'
import { dayWindow, minutesBetween, startOfDay, zoned } from './time'

test('timezone conversion: 09:00 in Colombo (+05:30) is 03:30 UTC', () => {
  const z = zoned(new Date('2026-12-17T03:30:00Z'), 'Asia/Colombo')
  assert.deepEqual([z.date, z.time], ['2026-12-17', '09:00'])
  assert.equal(zoned(new Date('2026-12-16T19:00:00Z'), 'Asia/Colombo').date, '2026-12-17') // 00:30 next day
})

test('the Colombo working day is 18:30 UTC to 18:30 UTC', () => {
  const w = dayWindow('2026-12-17', 'Asia/Colombo')
  assert.equal(w.from.toISOString(), '2026-12-16T18:30:00.000Z')
  assert.equal(w.to.toISOString(), '2026-12-17T18:30:00.000Z')
})

test('DST: the day window is 23 hours on the spring-forward day and 25 on the fall-back day (New York)', () => {
  const hours = (d: string) => { const w = dayWindow(d, 'America/New_York'); return (w.to.getTime() - w.from.getTime()) / 3_600_000 }
  assert.equal(hours('2026-03-08'), 23)
  assert.equal(hours('2026-11-01'), 25)
  assert.equal(hours('2026-06-10'), 24)
  assert.equal(startOfDay('2026-03-08', 'America/New_York').toISOString(), '2026-03-08T05:00:00.000Z')
  assert.equal(startOfDay('2026-03-09', 'America/New_York').toISOString(), '2026-03-09T04:00:00.000Z')
})

test('minutesBetween', () => {
  assert.equal(minutesBetween('09:00', '10:30'), 90)
  assert.equal(minutesBetween('09:00:00', '09:45:00'), 45)
})
