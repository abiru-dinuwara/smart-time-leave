import test from 'node:test'
import assert from 'node:assert/strict'
import { syncSummary } from './summary'

const zero = { inserted: 0, updated: 0, withdrawn: 0, recorded_changes: 0, unchanged: 0 }

test('empty calendar: says so plainly', () => {
  assert.match(syncSummary({ counts: zero, skipped: {}, found: 0 }, true), /No finished meetings found .* today/)
  assert.match(syncSummary({ counts: zero, skipped: {}, found: 0 }, false), /this day/)
})

test('counts, singular/plural, skips and recorded changes are explained', () => {
  const s = syncSummary({ counts: { ...zero, inserted: 1, unchanged: 2, withdrawn: 1, recorded_changes: 2 }, skipped: { all_day: 1, declined: 2, cancelled: 3 }, found: 3 }, true)
  assert.match(s, /3 finished meetings found: 1 new suggestion, 2 already listed/)
  assert.match(s, /1 suggestion was removed/)
  assert.match(s, /2 meetings you already decided on have changed/)
  assert.match(s, /Skipped: 1 all-day, 2 declined by you\./)
  assert.ok(!/cancelled/.test(s.split('Skipped')[1] ?? ''))
})
