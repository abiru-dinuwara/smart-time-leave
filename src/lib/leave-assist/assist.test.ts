// Run with:  npm test      (or  npx tsx --test src/lib/leave-assist/assist.test.ts)
//
// The assistant end to end with its data sources replaced by test doubles: per-year balances, failed
// schedule / balance retrieval, stale clarification answers. fakePreview() follows the database's
// preview rules; the real functions are tested in supabase/tests/98_update_0018_tests.sql.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { runAssist, requestKey, sanitizeAnswers, type AssistDeps, type AssistResponse } from './assist'
import { WorkCalendar } from './calendar'
import { AssistUnavailableError } from './errors'
import {
  HRM_PROJECT, PAY_PROJECT, calendarData, deadlineOf, fakePreview, milestoneOf, type CalendarOptions, type Used,
} from './test-support'
import type { DatedEvent } from './events'

interface Setup extends CalendarOptions {
  used?: Used
  events?: DatedEvent[]
  failCalendar?: boolean
  failProjects?: boolean
  failPreview?: boolean
  calendarRaw?: unknown
  previewRaw?: (draftDays: number) => unknown
}

function deps(s: Setup = {}): AssistDeps & { calls: { calendar: number; projects: number; preview: number } } {
  const data = calendarData(s)
  const cal = new WorkCalendar(data)
  const calls = { calendar: 0, projects: 0, preview: 0 }
  return {
    calls,
    async loadCalendar() {
      calls.calendar++
      if (s.failCalendar) throw new Error('boom: connection reset')
      return 'calendarRaw' in s ? s.calendarRaw : data
    },
    async loadProjects() {
      calls.projects++
      if (s.failProjects) throw new Error('boom')
      return { projects: [PAY_PROJECT, HRM_PROJECT], events: s.events ?? [deadlineOf(PAY_PROJECT, '2026-12-15')] }
    },
    async loadPreview(draft) {
      calls.preview++
      if (s.failPreview) throw new Error('boom')
      const p = fakePreview(cal, draft, s.used)
      return s.previewRaw ? s.previewRaw(draft.days) : p
    },
  }
}

const ask = (text: string, s: Setup = {}, answers?: unknown, answersKey?: unknown) =>
  runAssist({ text, answers, answersKey }, deps(s))

function kind<K extends AssistResponse['kind']>(r: AssistResponse, k: K) {
  assert.equal(r.kind, k, JSON.stringify(r))
  return r as Extract<AssistResponse, { kind: K }>
}

/* ---------- per-year balances ---------- */

test('31 Dec + 1 Jan with 1 day available in each year passes, with a year-by-year breakdown', async () => {
  const used: Used = { annual: { 2026: { approved: 13 }, 2027: { approved: 13 } } }
  // 31 Dec 2026 is a Thursday, 1 Jan 2027 a Friday (assumed working: no holiday configured on it)
  const r = kind(await ask('annual leave 31 December 2026 to 1 January 2027', { used }), 'confirm')
  assert.equal(r.draft.days, 2)
  assert.deepEqual(r.balance!.map((b) => [b.year, b.requested, b.remainingAfter, b.enough]), [[2026, 1, 0, true], [2027, 1, 0, true]])
})

test('the first year short → refused, naming that year, never a confirmation', async () => {
  const used: Used = { annual: { 2026: { approved: 14 } } }
  const r = kind(await ask('annual leave 31 December 2026 to 1 January 2027', { used }), 'reject')
  assert.match(r.reason, /in 2026/)
  assert.doesNotMatch(r.reason, /in 2027/)
  assert.equal(r.balance![0].enough, false)
  assert.equal(r.balance![1].enough, true)
})

test('the second year short → refused, naming that year', async () => {
  const used: Used = { annual: { 2027: { approved: 14 } } }
  const r = kind(await ask('annual leave 31 December 2026 to 1 January 2027', { used }), 'reject')
  assert.match(r.reason, /in 2027/)
  assert.doesNotMatch(r.reason, /in 2026/)
})

test('a valid cross-year request is not rejected for the first year before the per-year check', async () => {
  // plenty in 2026 for 1 day but nothing left in 2027: the first year alone would be fine, the second is the problem
  const used: Used = { annual: { 2026: { approved: 2 }, 2027: { approved: 14 } } }
  const r = kind(await ask('annual leave 31 December 2026 to 1 January 2027', { used }), 'reject')
  assert.deepEqual(r.balance!.map((b) => b.enough), [true, false])
})

test('a request entirely next year uses next year’s balance', async () => {
  const used: Used = { annual: { 2026: { approved: 14 }, 2027: { approved: 2 } } }
  const r = kind(await ask('annual leave 11 January 2027 for 3 days', { used }), 'confirm')
  assert.deepEqual(r.balance!.map((b) => [b.year, b.requested, b.remainingAfter]), [[2027, 3, 9]])
})

test('pending leave counts against the balance, as in the main workflow', async () => {
  const used: Used = { casual: { 2026: { approved: 3, pending: 3 } } }
  const ok = kind(await ask('casual leave 7 Dec', { used }), 'confirm')
  assert.equal(ok.balance![0].remainingAfter, 0)
  const over = kind(await ask('casual leave from 7 Dec for 2 days', { used }), 'reject')
  assert.match(over.reason, /1 day is left/)
  assert.match(over.reason, /3 pending/)
  assert.match(over.suggestion!, /You could take 1 day/)
})

test('unlimited leave: stated by the policy, shown as no limit', async () => {
  const r = kind(await ask('unpaid leave from 7 Dec for 20 days'), 'confirm')
  assert.equal(r.balance![0].unlimited, true)
  assert.equal(r.balance![0].remainingAfter, null)
})

test('"unlimited" is not assumed when no allowance data exists', async () => {
  const policies = [{ type: 'annual', days_per_year: 14 }] // nothing for casual
  const r = kind(await ask('casual leave 7 Dec', { policies }), 'error')
  assert.match(r.message, /could not be checked reliably/)
})

test('the preview saying "unlimited" while the policy has a limit is distrusted', async () => {
  const bad = (days: number) => ({
    error: null, days, years: [{ year: 2026, unlimited: true, allocated: null, approved: 0, pending: 0, requested: days, remaining_after: null }],
  })
  const r = kind(await ask('annual leave 7 Dec', { previewRaw: bad }), 'error')
  assert.match(r.message, /allowance changed/)
})

test('half-day deduction agrees with the preview (0.5) and with unequal sessions', async () => {
  const r = kind(await ask('annual leave afternoon of 7 Dec', { rule: (_d, wd) => (wd >= 1 && wd <= 5 ? [120, 420] : null) }), 'confirm')
  assert.equal(r.draft.days, 0.5)
  assert.equal(r.balance![0].requested, 0.5)
  assert.equal(r.balance![0].remainingAfter, 13.5)
})

test('an employee override on weekdays is reflected in both the dates and the balance', async () => {
  // works Tue–Sat: Fri 4 Dec + Sat 5 Dec + Tue 8 Dec = 3 days
  const rule = (_d: string, wd: number): [number, number] | null => (wd >= 2 && wd <= 6 ? [240, 240] : null)
  const r = kind(await ask('annual leave from 4 Dec for 3 days', { rule }), 'confirm')
  assert.equal(r.draft.end_date, '2026-12-08')
  assert.equal(r.balance![0].requested, 3)
})

test('the preview disagreeing with the dates (e.g. schedule changed meanwhile) is an error, not a confirmation', async () => {
  const r = kind(await ask('annual leave from 7 Dec for 2 days', { previewRaw: (d) => ({ error: null, days: d + 1, years: [] }) }), 'error')
  assert.match(r.message, /counts/)
})

test('the database refusing the preview is shown as a refusal with its own words', async () => {
  const r = kind(await ask('annual leave 7 Dec', { previewRaw: () => ({ error: 'Leave must not start in the past.' }) }), 'reject')
  assert.equal(r.reason, 'Leave must not start in the past.')
})

test('yearly figures that do not add up are never shown', async () => {
  const bad = (days: number) => ({
    error: null, days, years: [{ year: 2026, unlimited: false, allocated: 14, approved: 0, pending: 0, requested: days, remaining_after: 99 }],
  })
  kind(await ask('annual leave 7 Dec', { previewRaw: bad }), 'error')
})

/* ---------- failed retrieval ---------- */

test('schedule retrieval fails → helpful error, no date guessing, no Monday–Friday fallback', async () => {
  const r = kind(await ask('annual leave next friday', { failCalendar: true }), 'error')
  assert.match(r.message, /working schedule could not be loaded/)
  assert.match(r.message, /form below still works|fill in the leave form/)
})

test('a malformed schedule answer is refused, not defaulted', async () => {
  kind(await ask('annual leave next friday', { calendarRaw: { from: '2026-11-30' } }), 'error')
  kind(await ask('annual leave next friday', { calendarRaw: null }), 'error')
  kind(await ask('annual leave next friday', { calendarRaw: { ...calendarData(), to: '2040-01-01' } }), 'error')
})

test('balance retrieval fails → no confirmation', async () => {
  const r = kind(await ask('annual leave next friday', { failPreview: true }), 'error')
  assert.match(r.message, /balance could not be checked/)
})

test('project dates failing only matters when the request needs them', async () => {
  kind(await ask('annual leave next friday', { failProjects: true }), 'confirm')
  const r = kind(await ask('annual leave after the PAY deadline', { failProjects: true }), 'error')
  assert.match(r.message, /project dates could not be loaded/)
})

test('an unexpected exception becomes a plain error that keeps the manual form', async () => {
  const d = deps()
  d.loadPreview = async () => { throw new AssistUnavailableError('The balance service is down.', 'balance') }
  const r = kind(await runAssist({ text: 'annual leave next friday' }, d), 'error')
  assert.equal(r.message, 'The balance service is down.')
})

test('no preview request is made for a request that is still being clarified or refused', async () => {
  const d = deps()
  await runAssist({ text: 'annual leave 24 December 2026 to 22 December 2026' }, d)
  await runAssist({ text: 'annual leave every friday' }, d)
  assert.equal(d.calls.preview, 0)
})

test('the preview is requested exactly once for a confirmation (bounded database use)', async () => {
  const d = deps()
  kind(await runAssist({ text: 'unpaid leave from 7 Dec for 30 days' }, d), 'confirm')
  assert.equal(d.calls.preview, 1)
  assert.equal(d.calls.calendar, 1)
})

/* ---------- reversed ranges through the whole flow ---------- */

test('reversed range → question; the corrected date gives a balance-checked confirmation', async () => {
  const text = 'annual leave 24 December 2026 to 22 December 2026'
  const first = kind(await ask(text), 'clarify')
  assert.ok(first.questions.some((q) => q.id === 'endDate'))
  const done = kind(await ask(text, {}, { endDate: '2026-12-28' }, first.key), 'confirm')
  assert.equal(done.draft.start_date, '2026-12-24')
  assert.equal(done.draft.end_date, '2026-12-28')
  assert.ok(done.balance && done.balance.length === 1)
})

/* ---------- stale answers ---------- */

test('answers are only accepted with the key of the text they were asked about', async () => {
  const first = kind(await ask('annual leave 24 December 2026 to 22 December 2026'), 'clarify')
  // same answers, but the text was edited afterwards
  const edited = 'annual leave 9 December 2026 to 3 December 2026'
  const r = kind(await ask(edited, {}, { endDate: '2026-12-28' }, first.key), 'error')
  assert.match(r.message, /changed after that question/)
  // missing key
  kind(await ask('annual leave 24 December 2026 to 22 December 2026', {}, { endDate: '2026-12-28' }), 'error')
})

test('the key ignores case and extra spaces but not wording', () => {
  assert.equal(requestKey('Annual  leave  next Friday '), requestKey('annual leave next friday'))
  assert.notEqual(requestKey('annual leave next friday'), requestKey('annual leave next thursday'))
})

test('every response carries the key of the text it answered', async () => {
  const r = await ask('annual leave next friday')
  assert.equal(r.key, requestKey('annual leave next friday'))
  const e = await ask('   ')
  assert.equal(e.kind, 'error')
})

test('answers are validated: unknown keys, bad dates, bad types, bad event ids, huge values', () => {
  const bad: unknown[] = [
    { evil: 'x' },
    { startDate: '2026-02-30' },
    { startDate: 12345 },
    { leaveType: 'sabbatical' },
    { half: 'NOON' },
    { duration: '0' },
    { duration: '401' },
    { duration: '5; drop table' },
    { event: 'deadline:not-a-uuid' },
    { event: 'project:11111111-1111-4111-8111-111111111111' },
    { endDate: 'x'.repeat(500) },
    ['startDate'],
    'startDate',
  ]
  for (const b of bad) assert.ok('error' in sanitizeAnswers(b), JSON.stringify(b))
  const good = sanitizeAnswers({
    startDate: '2026-12-07', endDate: '2026-12-09', leaveType: 'sick', half: 'AM', duration: '3', event: `milestone:${'1'.repeat(8)}-1111-4111-8111-${'1'.repeat(12)}`,
  })
  assert.ok('answers' in good)
})

test('an event answer for an event the employee cannot see is ignored, not honoured', async () => {
  const secret = 'deadline:99999999-9999-4999-8999-999999999999'
  const first = kind(await ask('annual leave after the PAY release', { events: [deadlineOf(PAY_PROJECT, '2026-12-15')] }), 'clarify')
  const r = kind(await ask('annual leave after the PAY release', { events: [deadlineOf(PAY_PROJECT, '2026-12-15')] }, { event: secret }, first.key), 'clarify')
  assert.ok(r.questions.length > 0) // still a question: the unknown id never becomes a date
})

test('over-long text is refused before anything is loaded', async () => {
  const d = deps()
  const r = await runAssist({ text: 'x'.repeat(301) }, d)
  assert.equal(r.kind, 'error')
  assert.equal(d.calls.calendar, 0)
})

/* ---------- milestones through the whole flow ---------- */

test('release vs deadline through the whole flow shows the event and a different balance period', async () => {
  const release = milestoneOf(PAY_PROJECT, 1, 'release', 'Release 2.0', '2026-12-31')
  const events = [deadlineOf(PAY_PROJECT, '2026-12-15'), release]
  const rel = kind(await ask('annual leave after the PAY release for 2 days', { events }), 'confirm')
  assert.equal(rel.event?.kind, 'release')
  assert.equal(rel.draft.start_date, '2027-01-01')
  assert.deepEqual(rel.balance!.map((b) => b.year), [2027])
  const dl = kind(await ask('annual leave after the PAY deadline for 2 days', { events }), 'confirm')
  assert.equal(dl.event?.kind, 'deadline')
  assert.equal(dl.draft.start_date, '2026-12-16')
})

test('a missing release is never replaced by the deadline in the full flow', async () => {
  const r = kind(await ask('annual leave after the PAY release', { events: [deadlineOf(PAY_PROJECT, '2026-12-15')] }), 'clarify')
  assert.ok(r.questions.some((q) => q.id === 'startDate'))
})
