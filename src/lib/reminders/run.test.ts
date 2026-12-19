// Run with:  npx tsx --test src/lib/reminders/run.test.ts
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { channelConfig } from './channels'
import { describeRun, localParts, runReminders, type DueRow, type ReminderSettings, type Store } from './run'

const base: ReminderSettings = { enabled: true, hour: 17, email: true, slack: true, timezone: 'Asia/Colombo', orgName: 'Acme' }
const rows: DueRow[] = [
  { user_id: 'u1', email: 'ann@acme.test', full_name: 'Ann Perera', kind: 'timesheet_missing', item_count: 1, message: 'Your timesheet…', link: '/timesheet' },
  { user_id: 'u2', email: 'bob@acme.test', full_name: 'Bob Silva', kind: 'approvals_waiting', item_count: 3, message: '3 request(s)…', link: '/approvals' },
]
// 18:30 in Colombo (UTC+5:30) = 13:00 UTC
const AT_1830 = new Date('2026-12-15T13:00:00Z')
const AT_0900 = new Date('2026-12-15T03:30:00Z')

function fakeStore(s: ReminderSettings, due: DueRow[], already = new Set<string>()) {
  const log: { user: string; channel: string; status: string }[] = []
  const store: Store = {
    settings: async () => s,
    due: async () => due,
    record: async (r) => {
      const k = `${r.user}|${r.kind}|${r.date}|${r.channel}`
      if (already.has(k)) return false
      already.add(k)
      log.push({ user: r.user, channel: r.channel, status: r.status })
      return true
    },
  }
  return { store, log, already }
}

function fakeFetch() {
  const calls: { url: string; body: string }[] = []
  const f = (async (url: string | URL, init?: RequestInit) => {
    const u = String(url)
    calls.push({ url: u, body: String(init?.body ?? '') })
    if (u.includes('lookupByEmail')) return new Response(JSON.stringify({ ok: true, user: { id: 'U1' } }))
    if (u.includes('chat.postMessage')) return new Response(JSON.stringify({ ok: true }))
    return new Response('{}', { status: 200 })
  }) as typeof fetch
  return { f, calls }
}

const ENV_ALL = { RESEND_API_KEY: 're_x', REMINDER_FROM_EMAIL: 'Time <time@acme.test>', SLACK_BOT_TOKEN: 'xoxb-1', APP_URL: 'https://stl.acme.test/' }

test('local hour and date follow the company time zone', () => {
  assert.deepEqual(localParts(AT_1830, 'Asia/Colombo'), { date: '2026-12-15', hour: 18 })
  assert.deepEqual(localParts(new Date('2026-12-15T20:00:00Z'), 'Asia/Colombo'), { date: '2026-12-16', hour: 1 })
})

test('switched off → nothing is sent', async () => {
  const { store, log } = fakeStore({ ...base, enabled: false }, rows)
  const { f, calls } = fakeFetch()
  const r = await runReminders(store, { env: ENV_ALL, fetch: f, now: AT_1830 })
  assert.equal(r.ran, false)
  assert.equal(log.length + calls.length, 0)
})

test('hourly mode: before chosen hour → nothing is sent; "send now" overrides', async () => {
  const { store } = fakeStore(base, rows)
  const { f } = fakeFetch()
  assert.equal((await runReminders(store, { env: ENV_ALL, fetch: f, now: AT_0900, schedule: { kind: 'hourly', minuteUTC: 30 } })).ran, false)
  assert.equal((await runReminders(store, { env: ENV_ALL, fetch: f, now: AT_0900, force: true, schedule: { kind: 'hourly', minuteUTC: 30 } })).inApp, 2)
})

test('in-app, email and Slack DM per person, with absolute links', async () => {
  const { store, log } = fakeStore(base, rows)
  const { f, calls } = fakeFetch()
  const r = await runReminders(store, { env: ENV_ALL, fetch: f, now: AT_1830 })
  assert.equal(r.inApp, 2)
  assert.deepEqual(r.email, { sent: 2, failed: 0 })
  assert.equal(r.slack.sent, 2)
  assert.equal(log.filter((l) => l.channel === 'app').length, 2)
  const mail = calls.find((c) => c.url.includes('resend'))!
  assert.match(mail.body, /https:\/\/stl\.acme\.test\/timesheet/)
  assert.match(describeRun(r), /2 in-app reminders, 2 emails, 2 Slack messages/)
})

test('a second run the same day sends nothing again', async () => {
  const s = fakeStore(base, rows)
  const { f, calls } = fakeFetch()
  await runReminders(s.store, { env: ENV_ALL, fetch: f, now: AT_1830 })
  const before = calls.length
  const again = await runReminders(s.store, { env: ENV_ALL, fetch: f, now: AT_1830 })
  assert.equal(again.inApp, 0)
  assert.equal(calls.length, before)
})

test('email not configured → in-app still sent, email recorded as skipped', async () => {
  const { store, log } = fakeStore({ ...base, slack: false }, rows)
  const { f, calls } = fakeFetch()
  const r = await runReminders(store, { env: {}, fetch: f, now: AT_1830 })
  assert.equal(r.inApp, 2)
  assert.equal(calls.length, 0)
  assert.equal(log.filter((l) => l.channel === 'email' && l.status === 'skipped').length, 2)
})

test('a Slack webhook gets one summary with counts and no names', async () => {
  const { store } = fakeStore({ ...base, email: false }, rows)
  const { f, calls } = fakeFetch()
  const r = await runReminders(store, { env: { SLACK_WEBHOOK_URL: 'https://hooks.slack.com/services/T/B/x' }, fetch: f, now: AT_1830 })
  assert.equal(calls.length, 1)
  assert.equal(r.slack.summary, true)
  assert.match(calls[0].body, /1 person has not submitted/)
  assert.doesNotMatch(calls[0].body, /Ann|Bob/)
})

test('a failed email is reported, not fatal', async () => {
  const { store } = fakeStore({ ...base, slack: false }, rows.slice(0, 1))
  const f = (async () => new Response('no', { status: 422 })) as typeof fetch
  const r = await runReminders(store, { env: ENV_ALL, fetch: f, now: AT_1830 })
  assert.equal(r.inApp, 1)
  assert.deepEqual(r.email, { sent: 0, failed: 1 })
  assert.match(r.failures[0], /HTTP 422/)
})

test('channel configuration reports what is missing, never values', () => {
  const c = channelConfig({ RESEND_API_KEY: 're_x', REMINDER_FROM_EMAIL: 'not-an-email', SLACK_WEBHOOK_URL: 'https://example.com/x' })
  assert.equal(c.email.ready, false)
  assert.deepEqual(c.email.missing, ['REMINDER_FROM_EMAIL'])
  assert.equal(c.slack.mode, 'none')
  assert.equal(JSON.stringify(c).includes('re_x'), false)
})


test('daily cron no longer skips legacy 20:00 preference on consecutive days', async () => {
  const { store, log } = fakeStore({ ...base, hour: 20 }, rows)
  const { f } = fakeFetch()
  for (const day of ['2026-12-20', '2026-12-21', '2026-12-22']) {
    // Hobby can invoke within the scheduled UTC hour, including BEFORE the nominal minute.
    const now = new Date(day + 'T12:05:00Z')
    const opts = { now, env: ENV_ALL, fetch: f, schedule: { kind: 'daily', hourUTC: 12, minuteUTC: 30 } as const }
    const first = await runReminders(store, opts)
    assert.equal(first.ran, true)
    assert.equal(first.date, day)
    assert.equal(first.inApp, 2)
    assert.equal((await runReminders(store, opts)).inApp, 0)
  }
  assert.equal(log.filter(x => x.channel === 'app').length, 6)
})

test('hourly mode preserves a 20:00 local preference and sends only when due', async () => {
  const { store, log } = fakeStore({ ...base, hour: 20 }, rows)
  const { f } = fakeFetch()
  const opts = { env: ENV_ALL, fetch: f, schedule: { kind: 'hourly', minuteUTC: 30 } as const }
  const before = await runReminders(store, { ...opts, now: new Date('2026-12-21T14:29:00Z') })
  assert.equal(before.ran, false)
  assert.equal(log.length, 0)
  assert.equal((await runReminders(store, { ...opts, now: new Date('2026-12-21T14:30:00Z') })).inApp, 2)
  assert.equal((await runReminders(store, { ...opts, now: new Date('2026-12-21T15:30:00Z') })).inApp, 0)
})

test('daily mode uses the actual company-local date even when UTC is a different day', async () => {
  const { store } = fakeStore({ ...base, timezone: 'Pacific/Kiritimati', hour: 23, email: false, slack: false }, rows)
  const dates: string[] = []
  store.due = async date => { dates.push(date); return rows }
  const { f } = fakeFetch()
  const r = await runReminders(store, { env: {}, fetch: f, now: new Date('2026-12-20T12:30:00Z'), schedule: { kind: 'daily', hourUTC: 12, minuteUTC: 30 } })
  assert.equal(r.date, '2026-12-21')
  assert.deepEqual(dates, ['2026-12-21'])
})
