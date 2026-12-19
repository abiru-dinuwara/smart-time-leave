import { test } from 'node:test'
import assert from 'node:assert/strict'
import { dailyScheduleTime, parseReminderSchedule, reminderSchedule } from './schedule'
import vercel from '../../../vercel.json'

test('the settings and runner mode agree with the checked-in Vercel job', () => {
  const jobs = vercel.crons.filter(job => job.path === '/api/cron/reminders')
  assert.equal(jobs.length, 1)
  assert.deepEqual(reminderSchedule, parseReminderSchedule(jobs[0].schedule))
  const daily = parseReminderSchedule('30 12 * * *')
  assert.deepEqual(daily, { kind: 'daily', hourUTC: 12, minuteUTC: 30 })
  if (daily.kind !== 'daily') throw new Error('Expected daily')
  assert.equal(dailyScheduleTime(daily, 'Asia/Colombo', new Date('2026-12-20T00:00:00Z')), '18:00')
})

test('hourly scheduling is supported explicitly and invalid schedules fail fast', () => {
  assert.deepEqual(parseReminderSchedule('30 * * * *'), { kind: 'hourly', minuteUTC: 30 })
  assert.deepEqual(parseReminderSchedule('0 * * * *'), { kind: 'hourly', minuteUTC: 0 })
  for (const schedule of ['60 12 * * *', '30 24 * * *', '*/5 * * * *', '0 12 * * 1']) {
    assert.throws(() => parseReminderSchedule(schedule), /reminders schedule/)
  }
})

test('daily display handles company timezone and seasonal DST', () => {
  const daily = { kind: 'daily', minuteUTC: 30, hourUTC: 12 } as const
  assert.equal(dailyScheduleTime(daily, 'Europe/London', new Date('2026-12-20T00:00:00Z')), '12:30')
  assert.equal(dailyScheduleTime(daily, 'Europe/London', new Date('2026-07-20T00:00:00Z')), '13:30')
  assert.equal(dailyScheduleTime(daily, 'America/New_York', new Date('2026-12-20T00:00:00Z')), '07:30')
  assert.equal(dailyScheduleTime(daily, 'Invalid/Zone'), '12:30 UTC')
})
