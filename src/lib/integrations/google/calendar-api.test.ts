import test from 'node:test'
import assert from 'node:assert/strict'
import { listPrimaryEvents, MAX_PAGES, normaliseEvents, type RawEvent } from './calendar-api'
import { GoogleError } from './errors'

// MOCKED Google Calendar: fixtures only. The company time zone is Asia/Colombo (UTC+05:30, no DST).
const TZ = 'Asia/Colombo'
const DATE = '2026-12-17'
const NOW = new Date('2026-12-17T12:00:00Z') // 17:30 in Colombo: everything before it has finished
const dt = (local: string) => ({ dateTime: `${DATE}T${local}:00+05:30` })
const meeting = (id: string, summary: string, s: string, e: string, extra: Partial<RawEvent> = {}): RawEvent =>
  ({ id, status: 'confirmed', summary, start: dt(s), end: dt(e), attendees: [{ self: true, responseStatus: 'accepted' }, { responseStatus: 'accepted' }], ...extra })
const run = (events: RawEvent[], now = NOW) => normaliseEvents(events, { timeZone: TZ, date: DATE, now })

test('a finished meeting becomes a candidate with its real start, end and title', () => {
  const r = run([meeting('a', 'PAY - Project Planning Meeting', '09:00', '10:30')])
  assert.equal(r.candidates.length, 1)
  const c = r.candidates[0]
  assert.equal(c.externalId, 'a'); assert.equal(c.title, 'PAY - Project Planning Meeting')
  assert.equal(c.start.toISOString(), '2026-12-17T03:30:00.000Z'); assert.equal(c.end.toISOString(), '2026-12-17T05:00:00.000Z')
  assert.equal(c.selfResponse, 'accepted')
})

test('recurring meetings arrive as separate instances with their own ids and are all kept', () => {
  const r = run([meeting('weekly_20261217T033000Z', 'Standup', '09:00', '09:15'), meeting('weekly_20261217T060000Z', 'Standup', '11:30', '11:45')])
  assert.deepEqual(r.candidates.map((c) => c.externalId), ['weekly_20261217T033000Z', 'weekly_20261217T060000Z'])
})

test('exclusions: cancelled, declined, all-day, out of office, personal, free are never suggested', () => {
  const r = run([
    meeting('cancelled', 'Cancelled', '09:00', '10:00', { status: 'cancelled' }),
    meeting('declined', 'Declined', '09:00', '10:00', { attendees: [{ self: true, responseStatus: 'declined' }, {}] }),
    { id: 'allday', status: 'confirmed', summary: 'Conference', start: { date: DATE }, end: { date: '2026-12-18' } },
    meeting('ooo', 'Out of office', '09:00', '17:00', { eventType: 'outOfOffice' }),
    meeting('focus', 'Focus time', '09:00', '10:00', { eventType: 'focusTime' }),
    meeting('wl', 'Office', '09:00', '10:00', { eventType: 'workingLocation' }),
    meeting('personal', 'Dentist', '09:00', '10:00', { attendees: undefined }),
    meeting('solo', 'Block', '09:00', '10:00', { attendees: [{ self: true, responseStatus: 'accepted' }] }),
    meeting('free', 'FYI (free)', '09:00', '10:00', { transparency: 'transparent' }),
    meeting('keep', 'Real meeting', '13:00', '14:00'),
  ])
  assert.deepEqual(r.candidates.map((c) => c.externalId), ['keep'])
  assert.deepEqual(r.skipped, { cancelled: 1, declined: 1, all_day: 1, not_a_meeting: 3, no_visible_guests: 2, free: 1 })
  assert.deepEqual(r.cancelledIds, ['cancelled'])
})

test('busy work event with no visible guest can be requested for review without assuming organiser attendance', () => {
  for (const attendees of [undefined, [], [{ self: true, responseStatus: 'accepted' }]]) {
    const events = [meeting('a', 'PAY - Planning', '09:00', '10:30', { attendees, transparency: 'opaque' })]
    assert.equal(run(events).skipped.no_visible_guests, 1)
    const result = normaliseEvents(events, { timeZone: TZ, date: DATE, now: NOW, includeBusyWithoutGuests: true })
    assert.equal(result.candidates.length, 1)
    assert.equal(result.candidates[0].attendanceUnverified, true)
    assert.notEqual(result.candidates[0].selfResponse, 'organizer')
  }
})

test('the explicit include option never admits Free, declined, future, all-day or app-created leave events', () => {
  const result = normaliseEvents([
    meeting('free', 'PAY - FYI', '09:00', '10:30', { attendees: undefined, transparency: 'transparent' }),
    meeting('declined', 'PAY - Planning', '09:00', '10:30', { attendees: [{ self: true, responseStatus: 'declined' }] }),
    meeting('future', 'PAY - Tomorrow', '20:00', '21:00', { attendees: undefined }),
    { id: 'day', start: { date: DATE }, end: { date: '2026-12-18' } },
    meeting('leave', 'PAY - Renamed absence', '09:00', '10:30', { attendees: undefined, extendedProperties: { private: { stlApp: 'smart-time-leave' } } }),
    meeting('cancelled', 'PAY - Cancelled', '09:00', '10:30', { status: 'cancelled' }),
  ], { timeZone: TZ, date: DATE, now: NOW, includeBusyWithoutGuests: true })
  assert.deepEqual(result.candidates, [])
  assert.deepEqual(result.skipped, { free: 1, declined: 1, not_finished: 1, all_day: 1, app_generated: 1, cancelled: 1 })
})

test('additional unnamed guests count as guests; omitted lists remain candidates with a review note', () => {
  const result = run([
    meeting('additional', 'PAY - Workshop', '09:00', '10:30', { attendees: [{ self: true, responseStatus: 'accepted', additionalGuests: 1 }] }),
    meeting('omitted', 'PAY - Private guest list', '11:00', '11:30', { attendees: [], attendeesOmitted: true }),
  ])
  assert.equal(result.candidates.length, 2)
  assert.equal(result.candidates[0].attendanceUnverified, undefined)
  assert.equal(result.candidates[1].attendanceUnverified, true)
})

test('exclusions: meetings crossing midnight or with no length are never suggested', () => {
  const late = new Date('2026-12-18T12:00:00Z')
  const overnight: RawEvent = { ...meeting('overnight', 'Overnight', '23:00', '23:30'), end: { dateTime: '2026-12-18T00:30:00+05:30' } }
  const r = run([overnight, meeting('zero', 'Zero', '10:00', '10:00'), meeting('ok', 'Fine', '11:00', '11:30')], late)
  assert.deepEqual(r.candidates.map((c) => c.externalId), ['ok'])
  assert.equal(r.skipped.crosses_midnight, 1); assert.equal(r.skipped.no_duration, 1)
})

test('a meeting still running or not yet started is never suggested (unfinished / future)', () => {
  const now = new Date('2026-12-17T05:30:00Z') // 11:00 Colombo
  const r = run([meeting('done', 'Done', '09:00', '10:30'), meeting('running', 'Running', '10:30', '11:30'), meeting('later', 'Later', '14:00', '15:00')], now)
  assert.deepEqual(r.candidates.map((c) => c.externalId), ['done'])
  assert.equal(r.skipped.not_finished, 2)
})

test('an event of another day that merely overlaps the window is ignored (not counted, not suggested)', () => {
  const prev = { ...meeting('prev', 'Late call', '23:30', '23:45'), start: { dateTime: '2026-12-16T23:30:00+05:30' }, end: { dateTime: '2026-12-17T00:30:00+05:30' } }
  assert.equal(run([prev]).candidates.length, 0)
})

test('organiser (no self attendee entry) and tentative replies are labelled', () => {
  const org = meeting('org', 'Mine', '09:00', '10:00', { attendees: [{ responseStatus: 'accepted' }] })
  const tent = meeting('tent', 'Maybe', '11:00', '12:00', { attendees: [{ self: true, responseStatus: 'tentative' }, {}] })
  const r = run([org, tent])
  assert.deepEqual(r.candidates.map((c) => c.selfResponse), ['organizer', 'tentative'])
})

test('a meeting without a title still gets a safe label; events without an id are ignored; duplicates collapse', () => {
  const r = run([meeting('x', '   ', '09:00', '10:00'), { ...meeting('', 'No id', '09:00', '10:00'), id: undefined }, meeting('x', 'Dup', '09:00', '10:00')])
  assert.equal(r.candidates.length, 1); assert.equal(r.candidates[0].title, '(No title)')
})

test('daylight saving: wall-clock times are taken in the company zone (New York, summer)', () => {
  const ev: RawEvent = { id: 'ny', status: 'confirmed', summary: 'Sync', start: { dateTime: '2026-06-10T09:00:00-04:00' }, end: { dateTime: '2026-06-10T10:30:00-04:00' }, attendees: [{ self: true, responseStatus: 'accepted' }, {}] }
  const r = normaliseEvents([ev], { timeZone: 'America/New_York', date: '2026-06-10', now: new Date('2026-06-10T20:00:00Z') })
  assert.equal(r.candidates.length, 1)
})

test('leave events this app created are never imported as worked time (update 0022)', () => {
  // Same shape as a normal meeting — only the private marker tells them apart, never the title.
  const base = { status: 'confirmed', start: { dateTime: '2026-06-10T09:00:00Z' }, end: { dateTime: '2026-06-10T12:45:00Z' },
                 attendees: [{ self: true, responseStatus: 'accepted' }, {}] }
  const events: RawEvent[] = [
    { ...base, id: 'leave-am', summary: 'Out of Office', extendedProperties: { private: { stlApp: 'smart-time-leave', stlKind: 'approved-leave' } } },
    { ...base, id: 'renamed', summary: 'Team workshop', extendedProperties: { private: { stlApp: 'smart-time-leave', stlKind: 'approved-leave' } } },
    { ...base, id: 'someone-elses', summary: 'Out of Office', extendedProperties: { private: { other: 'app' } } },
    { ...base, id: 'real-meeting', summary: 'Design review' },
  ]
  const r = normaliseEvents(events, { timeZone: 'UTC', date: '2026-06-10', now: new Date('2026-06-10T20:00:00Z') })
  assert.deepEqual(r.candidates.map((c) => c.externalId).sort(), ['real-meeting', 'someone-elses'])
  assert.equal(r.skipped.app_generated, 2)
})

// ---- listing: pagination, request shape, error mapping -----------------------------------------------------------
function pages(...bodies: { status?: number; json: unknown }[]) {
  const urls: string[] = []; const auth: (string | undefined)[] = []
  const f = (async (url: string, init?: RequestInit) => {
    urls.push(url); auth.push((init?.headers as Record<string, string>)?.Authorization)
    const b = bodies.shift() ?? { status: 500, json: {} }
    return new Response(JSON.stringify(b.json), { status: b.status ?? 200 })
  }) as unknown as typeof fetch
  return { f, urls, auth }
}
const from = new Date('2026-12-16T18:30:00Z'), to = new Date('2026-12-17T18:30:00Z')

test('request: primary calendar, recurring expanded, window, company zone, minimal fields (no attendee e-mails, description, location)', async () => {
  const m = pages({ json: { items: [] } })
  await listPrimaryEvents('AT', from, to, TZ, m.f)
  const u = new URL(m.urls[0])
  assert.equal(u.pathname, '/calendar/v3/calendars/primary/events')
  assert.equal(u.searchParams.get('singleEvents'), 'true'); assert.equal(u.searchParams.get('orderBy'), 'startTime')
  assert.equal(u.searchParams.get('showDeleted'), 'true'); assert.equal(u.searchParams.get('timeZone'), TZ)
  assert.equal(u.searchParams.get('timeMin'), from.toISOString()); assert.equal(u.searchParams.get('timeMax'), to.toISOString())
  const fields = u.searchParams.get('fields')!
  for (const forbidden of ['description', 'location', 'email', 'hangoutLink', 'conferenceData', 'attachments', 'organizer', 'creator']) assert.ok(!fields.includes(forbidden), forbidden)
  assert.equal(m.auth[0], 'Bearer AT')
})

test('read-only: only GET requests are made', async () => {
  let method = ''
  const f = (async (_u: string, init?: RequestInit) => { method = init?.method ?? 'GET'; return new Response('{"items":[]}') }) as unknown as typeof fetch
  await listPrimaryEvents('AT', from, to, TZ, f)
  assert.equal(method, 'GET')
})

test('pagination: every page is followed', async () => {
  const m = pages({ json: { items: [{ id: '1' }], nextPageToken: 'p2' } }, { json: { items: [{ id: '2' }], nextPageToken: 'p3' } }, { json: { items: [{ id: '3' }] } })
  const all = await listPrimaryEvents('AT', from, to, TZ, m.f)
  assert.deepEqual(all.map((e) => e.id), ['1', '2', '3'])
  assert.equal(new URL(m.urls[1]).searchParams.get('pageToken'), 'p2')
})

test('malformed or partial event responses cannot be mistaken for a complete empty calendar', async () => {
  for (const body of [[], { items: null }, { items: [null] }, { items: [{}] }, { items: [], nextPageToken: 42 }]) {
    await assert.rejects(listPrimaryEvents('AT', from, to, TZ, pages({ json: body }).f), (e: GoogleError) => e.code === 'api')
  }
  assert.deepEqual(await listPrimaryEvents('AT', from, to, TZ, pages({ json: {} }).f), [])
})

test('pagination limit: a day that is too large is refused rather than treated as complete', async () => {
  const f = (async () => new Response(JSON.stringify({ items: [{ id: 'x' }], nextPageToken: 'more' }))) as unknown as typeof fetch
  await assert.rejects(listPrimaryEvents('AT', from, to, TZ, f), (e: GoogleError) => e.code === 'api')
  assert.ok(MAX_PAGES >= 4)
})

test('errors are mapped to safe codes', async () => {
  const code = async (status: number, json: unknown) => { try { await listPrimaryEvents('AT', from, to, TZ, pages({ status, json }).f) } catch (e) { return (e as GoogleError).code } return 'none' }
  assert.equal(await code(401, {}), 'unauthorized')
  assert.equal(await code(429, {}), 'rate_limited')
  assert.equal(await code(403, { error: { errors: [{ reason: 'rateLimitExceeded' }] } }), 'rate_limited')
  assert.equal(await code(403, { error: { errors: [{ reason: 'accessNotConfigured' }] } }), 'api_disabled')
  assert.equal(await code(403, { error: { errors: [{ reason: 'insufficientPermissions' }] } }), 'missing_permission')
  assert.equal(await code(500, {}), 'api')
  assert.equal(await code(200, { items: 'nope' }), 'api')
  await assert.rejects(listPrimaryEvents('AT', from, to, TZ, (async () => { throw new Error('boom AT') }) as unknown as typeof fetch), (e: GoogleError) => e.code === 'network' && !e.message.includes('AT'))
})

test('private and confidential events are excluded even with other attendees or opt-in for busy events', () => {
  const result = normaliseEvents([
    meeting('private', 'PAY - Personal appointment', '09:00', '10:00', { visibility: 'private' }),
    meeting('confidential', 'Private meeting', '10:00', '11:00', { visibility: 'confidential' }),
    meeting('work', 'PAY - Work meeting', '11:00', '12:00', { visibility: 'default' }),
  ], { timeZone: TZ, date: DATE, now: NOW, includeBusyWithoutGuests: true })
  assert.deepEqual(result.candidates.map(c => c.externalId), ['work'])
  assert.equal(result.skipped.private_event, 2)
})
