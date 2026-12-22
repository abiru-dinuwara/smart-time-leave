// The approved-leave calendar worker (update 0022) against an in-memory outbox and a mocked Google.
// These prove OUR behaviour: what is created, updated and deleted, what is retried, what asks for a
// reconnection, that one employee's failure never touches another's, and what the employee is shown.
// They are NOT a test against the real Google Calendar API.
import test from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes } from 'node:crypto'
import { ctx, encrypt } from '../crypto'
import type { Deps, Store, TokenRow } from './service'
import { eventIdFor } from './leave-events'
import {
  classify, LEAVE_SYNC_TEXT, leaveSyncState, runLeaveCalendarJobs,
  type ClaimedJob, type CompleteArgs, type LeaveCalendarStore, type LeaveSyncRow,
} from './leave-calendar'
import { GoogleError } from './errors'

const KEY = randomBytes(32)
const CFG = { clientId: 'cid', clientSecret: 'secret', redirectUri: 'http://localhost/cb' }
const NOW = new Date('2026-12-17T04:00:00Z')

function deps(users: Record<string, { token: string; status?: 'active' | 'needs_reconnect' }>, f: typeof fetch): Deps {
  const store = {
    async tokensGet(user: string): Promise<TokenRow | null> {
      const u = users[user]
      if (!u) return null
      return {
        connectionId: `c-${user}`, email: `${user}@x.test`, status: u.status ?? 'active',
        encryptedAccess: encrypt(u.token, ctx(user, 'google_calendar', 'access'), KEY),
        encryptedRefresh: null, expiresAt: new Date(NOW.getTime() + 3600_000),
      }
    },
    async connectionMark() { /* recorded in the database in real life */ },
  } as unknown as Store
  return { store, cfg: CFG, key: KEY, fetch: f, now: () => NOW }
}

class MemOutbox implements LeaveCalendarStore {
  done: CompleteArgs[] = []
  cleared: string[] = []
  constructor(public queue: ClaimedJob[]) {}
  async claim(limit: number, userId: string | null) {
    const take = this.queue.filter((j) => !userId || j.userId === userId).slice(0, limit)
    this.queue = this.queue.filter((j) => !take.includes(j))
    return take
  }
  async complete(a: CompleteArgs) { this.done.push(a); return a.ok ? 'synced' : 'retry' }
  async clearWritePermission(u: string) { this.cleared.push(u) }
}

const job = (over: Partial<ClaimedJob> = {}): ClaimedJob => ({
  id: '3f1d2c4b-5a6e-7f80-91a2-b3c4d5e6f701', userId: 'u1', leaveRequestId: 'leave-1', workDate: '2026-12-24',
  leaveSession: 'full', allDay: true, startMin: null, endMin: null, timeZone: 'Asia/Colombo',
  desiredState: 'present', googleEventId: null, attempts: 1, ...over,
})
const res = (status: number, body?: unknown) => new Response(body === undefined ? null : JSON.stringify(body), { status })

test('an approved day with no event yet is created once, and the event id is stored', async () => {
  const calls: string[] = []
  const f = (async (url: string, init: RequestInit) => { calls.push(`${init.method} ${String(url).split('?')[0]}`); return res(200, { id: 'ev-1' }) }) as unknown as typeof fetch
  const box = new MemOutbox([job()])
  const r = await runLeaveCalendarJobs(deps({ u1: { token: 't1' } }, f), box)
  assert.deepEqual(r, { claimed: 1, created: 1, updated: 0, deleted: 0, retrying: 0, failed: 0 })
  assert.deepEqual(box.done, [{ id: job().id, ok: true, eventId: 'ev-1' }])
  assert.deepEqual(calls, ['POST https://www.googleapis.com/calendar/v3/calendars/primary/events'])
})

test('a day that already has an event is updated, never created a second time', async () => {
  const calls: string[] = []
  const f = (async (url: string, init: RequestInit) => { calls.push(String(init.method)); return res(200, { id: 'ev-1' }) }) as unknown as typeof fetch
  const box = new MemOutbox([job({ googleEventId: 'ev-1' })])
  const r = await runLeaveCalendarJobs(deps({ u1: { token: 't1' } }, f), box)
  assert.equal(r.updated, 1)
  assert.equal(r.created, 0)
  assert.deepEqual(calls, ['PATCH'])
})

test('a cancelled day deletes its event and keeps no event id', async () => {
  const f = (async (url: string, init: RequestInit) => { assert.equal(init.method, 'DELETE'); return res(204) }) as unknown as typeof fetch
  const box = new MemOutbox([job({ desiredState: 'absent', googleEventId: 'ev-1' })])
  const r = await runLeaveCalendarJobs(deps({ u1: { token: 't1' } }, f), box)
  assert.equal(r.deleted, 1)
  assert.deepEqual(box.done, [{ id: job().id, ok: true }])
})

test('a cancelled day that never reached Google is settled without calling Google at all', async () => {
  const f = (async () => { throw new Error('Google must not be called') }) as unknown as typeof fetch
  const box = new MemOutbox([job({ desiredState: 'absent', googleEventId: null })])
  const r = await runLeaveCalendarJobs(deps({ u1: { token: 't1' } }, f), box)
  assert.equal(r.deleted, 1)
  assert.equal(box.done[0].ok, true)
})

test('half-day leave sends the session hours that came from the employee schedule', async () => {
  let body: Record<string, { dateTime?: string; timeZone?: string }> = {}
  const f = (async (url: string, init: RequestInit) => { body = JSON.parse(String(init.body)); return res(200, { id: 'ev-am' }) }) as unknown as typeof fetch
  const box = new MemOutbox([job({ allDay: false, startMin: 510, endMin: 765, leaveSession: 'AM' })])
  await runLeaveCalendarJobs(deps({ u1: { token: 't1' } }, f), box)
  assert.deepEqual(body.start, { dateTime: '2026-12-24T08:30:00', timeZone: 'Asia/Colombo' })
  assert.deepEqual(body.end, { dateTime: '2026-12-24T12:45:00', timeZone: 'Asia/Colombo' })
})

for (const session of [
  { name: 'AM', start: 540, end: 720, startTime: '09:00:00', endTime: '12:00:00' },
  { name: 'PM', start: 780, end: 1020, startTime: '13:00:00', endTime: '17:00:00' },
] as const) {
  test(`M070 requeued ${session.name} patches the same Google event with the changed schedule`, async () => {
    const calls: { url: string; method: string; body: Record<string, unknown> }[] = []
    const f = (async (url: string, init: RequestInit) => {
      calls.push({ url: String(url), method: String(init.method), body: JSON.parse(String(init.body)) })
      return res(200, { id: 'existing-half-day' })
    }) as unknown as typeof fetch
    const box = new MemOutbox([job({
      leaveSession: session.name, allDay: false, startMin: session.start, endMin: session.end,
      googleEventId: 'existing-half-day',
    })])
    const result = await runLeaveCalendarJobs(deps({ u1: { token: 't1' } }, f), box)
    assert.equal(result.updated, 1)
    assert.equal(result.created, 0)
    assert.equal(calls.length, 1)
    assert.equal(calls[0].method, 'PATCH')
    assert.equal(calls[0].url, 'https://www.googleapis.com/calendar/v3/calendars/primary/events/existing-half-day?sendUpdates=none')
    assert.deepEqual(calls[0].body.start, { dateTime: `2026-12-24T${session.startTime}`, timeZone: 'Asia/Colombo' })
    assert.deepEqual(calls[0].body.end, { dateTime: `2026-12-24T${session.endTime}`, timeZone: 'Asia/Colombo' })
    assert.deepEqual(box.done, [{ id: job().id, ok: true, eventId: 'existing-half-day' }])
  })
}

test('a rate limit is retried later; nothing is marked failed and nothing is created twice', async () => {
  const f = (async () => res(429, {})) as unknown as typeof fetch
  const box = new MemOutbox([job()])
  const r = await runLeaveCalendarJobs(deps({ u1: { token: 't1' } }, f), box)
  assert.equal(r.retrying, 1)
  assert.deepEqual(box.done, [{ id: job().id, ok: false, error: 'rate_limited', retryable: true, reconnect: false }])
})

test('a withdrawn Google authorisation stops the day and asks the employee to reconnect', async () => {
  const f = (async () => res(401, {})) as unknown as typeof fetch
  const box = new MemOutbox([job()])
  const r = await runLeaveCalendarJobs(deps({ u1: { token: 't1' } }, f), box)
  assert.equal(r.failed, 1)
  assert.deepEqual(box.done, [{ id: job().id, ok: false, error: 'revoked', retryable: false, reconnect: true }])
})

test('a missing write permission is recorded, so the app stops trying until it is granted again', async () => {
  const f = (async () => res(403, { error: { errors: [{ reason: 'insufficientPermissions' }] } })) as unknown as typeof fetch
  const box = new MemOutbox([job()])
  const r = await runLeaveCalendarJobs(deps({ u1: { token: 't1' } }, f), box)
  assert.equal(r.failed, 1)
  assert.deepEqual(box.cleared, ['u1'])
  assert.equal(box.done[0].error, 'missing_permission')
  assert.equal(box.done[0].retryable, false)
})

test('an employee whose token cannot be refreshed does not hold up anybody else', async () => {
  const f = (async () => res(200, { id: 'ev-ok' })) as unknown as typeof fetch
  const box = new MemOutbox([
    job({ id: '11111111-1111-4111-8111-111111111111', userId: 'gone' }),
    job({ id: '22222222-2222-4222-8222-222222222222', userId: 'u1' }),
  ])
  const r = await runLeaveCalendarJobs(deps({ u1: { token: 't1' } }, f), box)   // "gone" has no connection
  assert.equal(r.created, 1)
  assert.equal(r.failed, 1)
  const bad = box.done.find((d) => d.id.startsWith('1111'))!
  assert.equal(bad.reconnect, true)
  assert.equal(box.done.find((d) => d.id.startsWith('2222'))!.ok, true)
})

test('one employee gets one access token however many days they have', async () => {
  let posts = 0
  const f = (async () => { posts++; return res(200, { id: `ev-${posts}` }) }) as unknown as typeof fetch
  const box = new MemOutbox([
    job({ id: '33333333-3333-4333-8333-333333333331', workDate: '2026-12-24' }),
    job({ id: '33333333-3333-4333-8333-333333333332', workDate: '2026-12-28' }),
    job({ id: '33333333-3333-4333-8333-333333333333', workDate: '2026-12-29' }),
  ])
  const r = await runLeaveCalendarJobs(deps({ u1: { token: 't1' } }, f), box)
  assert.equal(r.created, 3)
  assert.equal(posts, 3)
})

test('nothing to do: Google is not called and no outcome is written', async () => {
  const f = (async () => { throw new Error('no calls expected') }) as unknown as typeof fetch
  const box = new MemOutbox([])
  assert.deepEqual(await runLeaveCalendarJobs(deps({}, f), box), { claimed: 0, created: 0, updated: 0, deleted: 0, retrying: 0, failed: 0 })
  assert.deepEqual(box.done, [])
})

test('the deterministic id means a timed-out create cannot leave two events behind', async () => {
  let n = 0
  const f = (async (url: string, init: RequestInit) => {
    n++
    if (init.method === 'POST' && n === 1) return res(409, {})     // the first attempt did get through
    return res(200, { id: eventIdFor(job().id) })
  }) as unknown as typeof fetch
  const box = new MemOutbox([job()])
  const r = await runLeaveCalendarJobs(deps({ u1: { token: 't1' } }, f), box)
  assert.equal(r.created, 1)
  assert.equal(box.done[0].eventId, eventIdFor(job().id))
})

test('errors are classified the way the retry rules expect', () => {
  assert.deepEqual(classify(new GoogleError('revoked', 'x')), { code: 'revoked', retryable: false, reconnect: true, permission: false })
  assert.deepEqual(classify(new GoogleError('missing_permission', 'x')), { code: 'missing_permission', retryable: false, reconnect: false, permission: true })
  assert.equal(classify(new GoogleError('rate_limited', 'x')).retryable, true)
  assert.equal(classify(new GoogleError('network', 'x')).retryable, true)
  assert.equal(classify(new Error('odd')).retryable, true)
})

// ----------------------------------------------------------------- what the employee is shown
const row = (o: Partial<LeaveSyncRow> = {}): LeaveSyncRow =>
  ({ work_date: '2026-12-24', desired_state: 'present', sync_status: 'synced', google_event_id: 'ev', ...o })
const conn = (o: Partial<Parameters<typeof leaveSyncState>[1]> = {}) =>
  ({ connected: true, needsReconnect: false, leaveSyncEnabled: true, writeGranted: true, ...o })

test('the leave list shows one plain state per request', () => {
  assert.equal(leaveSyncState([row()], conn()), 'synced')
  assert.equal(leaveSyncState([row(), row({ sync_status: 'pending', google_event_id: null })], conn()), 'pending')
  assert.equal(leaveSyncState([row({ sync_status: 'failed' })], conn()), 'failed')
  assert.equal(leaveSyncState([row({ sync_status: 'pending' })], conn({ needsReconnect: true })), 'reconnect')
  assert.equal(leaveSyncState([row({ desired_state: 'absent', google_event_id: null })], conn()), 'cancellation_synced')
  assert.equal(leaveSyncState([row({ sync_status: 'orphaned' })], conn({ connected: false })), 'left_behind')
  assert.equal(leaveSyncState([row()], conn({ connected: false })), 'not_connected')
  // nothing queued for this request
  assert.equal(leaveSyncState([], conn()), null)
  assert.equal(leaveSyncState([], conn({ leaveSyncEnabled: false })), 'disabled')
  assert.equal(leaveSyncState([], { connected: false, needsReconnect: false, leaveSyncEnabled: false, writeGranted: false }), 'not_connected')
  assert.equal(leaveSyncState([row({ sync_status: 'failed' })], conn({ writeGranted: false })), 'permission_required')
  assert.equal(leaveSyncState([], conn({ writeGranted: false })), 'permission_required')
  for (const k of Object.keys(LEAVE_SYNC_TEXT)) assert.ok(LEAVE_SYNC_TEXT[k as keyof typeof LEAVE_SYNC_TEXT].length > 3)
})


test('a refused access token is refreshed once and the calendar write succeeds', async () => {
  const calls: string[] = []
  const f = (async (url: string, init: RequestInit) => {
    if (String(url).includes('oauth2.googleapis.com/token')) {
      calls.push('refresh')
      return res(200, { access_token: 'fresh', expires_in: 3600 })
    }
    const auth = (init.headers as Record<string, string>).Authorization
    calls.push(auth)
    return auth === 'Bearer fresh' ? res(200, { id: 'ev-new' }) : res(401, {})
  }) as unknown as typeof fetch
  const d = deps({ u1: { token: 'stale' } }, f)
  const originalGet = d.store.tokensGet.bind(d.store)
  d.store.tokensGet = async (user) => {
    const row = await originalGet(user)
    return row && { ...row, encryptedRefresh: encrypt('refresh-token', ctx(user, 'google_calendar', 'refresh'), KEY) }
  }
  d.store.tokensUpdate = async () => true
  const box = new MemOutbox([job()])
  const result = await runLeaveCalendarJobs(d, box)
  assert.equal(result.created, 1)
  assert.deepEqual(calls, ['Bearer stale', 'refresh', 'Bearer fresh'])
  assert.equal(box.done[0].eventId, 'ev-new')
})
