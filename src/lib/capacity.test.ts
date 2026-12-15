// Run with:  npx tsx --test src/lib/capacity.test.ts
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { capacityWarnings, horizon, scopesFor, summariseWeeks, type CapacityRow } from './capacity'

const row = (user: string, week: string, working: number, leave: number, pending = 0): CapacityRow => ({
  user_id: user, full_name: user, department: 'Eng', role: 'employee', week_start: week,
  working_minutes: working, leave_minutes: leave, pending_minutes: pending, available_minutes: Math.max(0, working - leave),
})

test('weeks are summed and sorted, with the share of time available', () => {
  const w = summariseWeeks([row('a', '2026-12-21', 2400, 2400), row('b', '2026-12-14', 2400, 0), row('b', '2026-12-21', 2400, 0, 960)])
  assert.deepEqual(w.map((x) => x.week_start), ['2026-12-14', '2026-12-21'])
  assert.equal(w[1].ratio, 0.5)
  assert.equal(w[1].away, 1)
  assert.equal(w[1].ratioIfPending, (2400 - 960) / 4800)
})
test('a week with nobody scheduled counts as fully available, never divides by zero', () => {
  const w = summariseWeeks([row('a', '2026-12-28', 0, 0)])
  assert.equal(w[0].ratio, 1)
})
test('warnings name the short weeks, including those at risk from pending leave', () => {
  const weeks = summariseWeeks([row('a', '2026-12-14', 2400, 0, 1800), row('b', '2026-12-14', 2400, 0), row('a', '2026-12-21', 2400, 2400), row('b', '2026-12-21', 2400, 0)])
  const msgs = capacityWarnings(weeks, (s) => s)
  assert.equal(msgs.length, 2)
  assert.match(msgs[0], /pending leave/)
  assert.match(msgs[1], /only 50%/)
})
test('horizon starts on Monday and covers whole weeks', () => {
  assert.deepEqual(horizon('2026-12-17', 4), { from: '2026-12-14', to: '2027-01-10' })
})
test('scopes per role', () => {
  assert.deepEqual(scopesFor('manager'), ['team'])
  assert.deepEqual(scopesFor('pm'), ['project'])
  assert.deepEqual(scopesFor('employee'), [])
  assert.deepEqual(scopesFor('admin'), [])
})
