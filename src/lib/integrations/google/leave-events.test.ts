// What is actually written into the employee's calendar for one approved leave day (update 0022),
// and how the three write calls behave when Google answers awkwardly. Google is mocked throughout.
import test from 'node:test'
import assert from 'node:assert/strict'
import {
  APP_KIND_KEY, APP_KIND_LEAVE, APP_MARKER_KEY, APP_MARKER_VALUE, buildLeaveEvent, clock, deleteLeaveEvent,
  eventIdFor, insertLeaveEvent, LEAVE_EVENT_TITLE, patchLeaveEvent, type LeaveEventJob,
} from './leave-events'
import { GoogleError } from './errors'

const JOB: LeaveEventJob = {
  id: '3f1d2c4b-5a6e-7f80-91a2-b3c4d5e6f701', workDate: '2026-12-24', allDay: true,
  startMin: null, endMin: null, timeZone: 'Asia/Colombo', leaveRequestId: 'leave-1',
}
const half = (startMin: number, endMin: number): LeaveEventJob => ({ ...JOB, allDay: false, startMin, endMin })
const res = (status: number, body?: unknown) => new Response(body === undefined ? null : JSON.stringify(body), { status })

test('a full day becomes an all-day busy, private event with no leave detail and nobody invited', () => {
  const b = buildLeaveEvent(JOB, 'https://app.example.com')
  assert.equal(b.summary, LEAVE_EVENT_TITLE)
  assert.deepEqual(b.start, { date: '2026-12-24' })
  assert.deepEqual(b.end, { date: '2026-12-25' })      // Google's end date is exclusive
  assert.equal(b.transparency, 'opaque')               // shown as busy
  assert.equal(b.visibility, 'private')
  assert.equal(b.source?.title, 'Smart Time & Leave')
  assert.equal(b.extendedProperties.private[APP_MARKER_KEY], APP_MARKER_VALUE)
  assert.equal(b.extendedProperties.private[APP_KIND_KEY], APP_KIND_LEAVE)
  assert.deepEqual(b.reminders, { useDefault: false, overrides: [] })
  const text = JSON.stringify(b).toLowerCase()
  for (const secret of ['sick', 'annual', 'reason', 'medical', 'attendee']) assert.ok(!text.includes(secret), `must not send "${secret}"`)
  assert.ok(!('attendees' in b))
})

test('a half day blocks exactly the scheduled session, in the company time zone', () => {
  const am = buildLeaveEvent(half(510, 765))          // 08:30-12:45
  assert.deepEqual(am.start, { dateTime: '2026-12-24T08:30:00', timeZone: 'Asia/Colombo' })
  assert.deepEqual(am.end, { dateTime: '2026-12-24T12:45:00', timeZone: 'Asia/Colombo' })
  const pm = buildLeaveEvent(half(810, 1050))         // 13:30-17:30
  assert.deepEqual(pm.start, { dateTime: '2026-12-24T13:30:00', timeZone: 'Asia/Colombo' })
  assert.deepEqual(pm.end, { dateTime: '2026-12-24T17:30:00', timeZone: 'Asia/Colombo' })
  assert.equal(clock(0), '00:00:00')
  assert.equal(clock(1439), '23:59:00')
  assert.throws(() => buildLeaveEvent({ ...JOB, allDay: false }))
})

test('the month boundary is handled by the calendar, not by arithmetic on the day number', () => {
  assert.deepEqual(buildLeaveEvent({ ...JOB, workDate: '2026-12-31' }).end, { date: '2027-01-01' })
  assert.deepEqual(buildLeaveEvent({ ...JOB, workDate: '2028-02-29' }).end, { date: '2028-03-01' })
})

test('the event id is stable, Google-legal and different for each job', () => {
  const id = eventIdFor(JOB.id)
  assert.equal(id, eventIdFor(JOB.id))
  assert.notEqual(id, eventIdFor('00000000-0000-0000-0000-000000000001'))
  assert.ok(/^stl[0-9a-v]{32}$/.test(id), id)
  assert.ok(id.length >= 5 && id.length <= 1024)
})

test('insert: a repeat after a timed-out attempt updates the same event instead of making a second one', async () => {
  const calls: { method: string; url: string }[] = []
  const f = (async (url: string, init: RequestInit) => {
    calls.push({ method: String(init.method), url: String(url) })
    return calls.length === 1 ? res(409, { error: { message: 'duplicate' } }) : res(200, { id: eventIdFor(JOB.id) })
  }) as unknown as typeof fetch
  const out = await insertLeaveEvent('tok', JOB, f)
  assert.deepEqual(out, { ok: true, eventId: eventIdFor(JOB.id) })
  assert.deepEqual(calls.map((c) => c.method), ['POST', 'PATCH'])
  assert.ok(calls[0].url.includes('sendUpdates=none'))
})

test('patch: an event the person deleted by hand is created again, and the new id is reported', async () => {
  const seen: string[] = []
  const f = (async (url: string, init: RequestInit) => {
    seen.push(String(init.method))
    return String(init.method) === 'PATCH' ? res(410, {}) : res(200, { id: 'fresh-id' })
  }) as unknown as typeof fetch
  assert.deepEqual(await patchLeaveEvent('tok', 'old-id', JOB, f), { ok: true, eventId: 'fresh-id' })
  assert.deepEqual(seen, ['PATCH', 'POST'])
})

test('delete: an event that is already gone counts as done', async () => {
  for (const status of [204, 404, 410]) {
    const f = (async () => res(status)) as unknown as typeof fetch
    assert.deepEqual(await deleteLeaveEvent('tok', 'ev', f), { ok: true, eventId: null })
  }
})

test('Google errors are translated, never passed through as text', async () => {
  const cases: [number, unknown, string][] = [
    [401, {}, 'unauthorized'],
    [403, { error: { errors: [{ reason: 'insufficientPermissions' }] } }, 'missing_permission'],
    [403, { error: { errors: [{ reason: 'rateLimitExceeded' }] } }, 'rate_limited'],
    [429, {}, 'rate_limited'],
    [500, {}, 'api'],
  ]
  for (const [status, body, code] of cases) {
    const f = (async () => res(status, body)) as unknown as typeof fetch
    await assert.rejects(insertLeaveEvent('tok', JOB, f), (e: unknown) => e instanceof GoogleError && e.code === code, `${status} -> ${code}`)
  }
  const dead = (async () => { throw new Error('offline') }) as unknown as typeof fetch
  await assert.rejects(deleteLeaveEvent('tok', 'ev', dead), (e: unknown) => e instanceof GoogleError && e.code === 'network')
})

test('normal approval/cron calls omit source metadata when no source URL is available', () => {
  assert.equal(buildLeaveEvent(JOB).source, undefined)
  assert.equal(buildLeaveEvent(JOB, 'https://app.example.com').source?.url, 'https://app.example.com')
})

test('a half-day ending at minute 1440 ends at midnight the next day', () => {
  assert.deepEqual(buildLeaveEvent(half(1200, 1440)).end, { dateTime: '2026-12-25T00:00:00', timeZone: 'Asia/Colombo' })
})
