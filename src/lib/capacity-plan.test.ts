// The capacity formulas (update 0023). These are the numbers every screen and export shows, so
// each rule is pinned down here: no negative capacity, no double counting, pending never deducted,
// no averaging of percentages, and no made-up value when there is nothing to divide by.
import test from 'node:test'
import assert from 'node:assert/strict'
import {
  addCells, buildMatrix, cellOf, cellSummary, EMPTY_CELL, effortVariance, hours, pct, STATE_LABEL,
  stateOf, sumCells, utilisation, utilisationBand, type PlanRow,
} from './capacity-plan'

const H = 60
const row = (o: Partial<PlanRow> = {}): PlanRow => ({
  user_id: 'u1', full_name: 'Ann Fernando', department: 'Delivery', role: 'employee', emp_no: 'E-1',
  bucket_start: '2026-12-21', scheduled_minutes: 40 * H, leave_minutes: 0, pending_minutes: 0,
  available_minutes: 40 * H, allocated_minutes: 0, working_days: 5, leave_days: 0, ...o,
})

test('the five formulas: available, remaining, over and allocation', () => {
  const c = cellOf({ scheduled: 40 * H, leave: 8 * H, planned: 20 * H })
  assert.equal(c.available, 32 * H)          // scheduled − leave
  assert.equal(c.remaining, 12 * H)          // available − planned
  assert.equal(c.over, 0)
  assert.equal(pct(c.allocation), '63%')     // 20 / 32
  const o = cellOf({ scheduled: 40 * H, leave: 16 * H, planned: 30 * H })
  assert.equal(o.available, 24 * H)
  assert.equal(o.remaining, -6 * H)          // a shortfall is shown as a negative remainder
  assert.equal(o.over, 6 * H)                // …and as a positive overallocation
  assert.equal(pct(o.allocation), '125%')
})

test('available capacity can never go negative, however much leave is reported', () => {
  const c = cellOf({ scheduled: 8 * H, leave: 20 * H, planned: 0 })
  assert.equal(c.available, 0)
  assert.equal(c.leave, 8 * H)               // the surplus is dropped, not carried
  assert.equal(c.allocation, null)           // nothing to divide by
  assert.equal(stateOf(c), 'full_leave')
})

test('pending leave is reported but never deducted', () => {
  const c = cellOf({ scheduled: 40 * H, leave: 0, pending: 16 * H, planned: 10 * H })
  assert.equal(c.available, 40 * H)
  assert.equal(c.pending, 16 * H)
  assert.equal(c.remaining, 30 * H)
  assert.ok(cellSummary(c, 'Ann', 'this week').includes('pending leave not yet deducted'))
})

test('a zero-capacity person and a non-working period produce no invented percentages', () => {
  const none = cellOf({ scheduled: 0, leave: 0, planned: 0 })
  assert.deepEqual(none, { ...EMPTY_CELL })
  assert.equal(stateOf(none), 'non_working')
  assert.equal(pct(none.allocation), '—')
  assert.equal(utilisation(0, 0), null)
  assert.equal(utilisationBand(null), 'none')
  // planned work on a period with no scheduled time is still shown as an overallocation
  const ghost = cellOf({ scheduled: 0, leave: 0, planned: 5 * H })
  assert.equal(ghost.over, 5 * H)
  assert.equal(stateOf(ghost), 'over')   // planned work on a day nobody works is still a problem
})

test('part-time and half-day leave keep their own proportions', () => {
  // 3 days × 6 h, one half-day of leave (3 h)
  const c = cellOf({ scheduled: 18 * H, leave: 3 * H, planned: 12 * H, workingDays: 3, leaveDays: 0.5 })
  assert.equal(c.available, 15 * H)
  assert.equal(pct(c.allocation), '80%')
  assert.equal(stateOf(c), 'free')
  assert.equal(c.leaveDays, 0.5)
})

test('cells add up without double counting, and the state follows the total', () => {
  const week1 = cellOf({ scheduled: 40 * H, leave: 0, planned: 40 * H, workingDays: 5 })
  const week2 = cellOf({ scheduled: 40 * H, leave: 40 * H, planned: 10 * H, workingDays: 5, leaveDays: 5 })
  const both = addCells(week1, week2)
  assert.equal(both.scheduled, 80 * H)
  assert.equal(both.available, 40 * H)       // the second week contributes nothing
  assert.equal(both.planned, 50 * H)
  // week 2 plans 10 h that cannot be worked; week 1's spare time does not cancel it
  assert.equal(both.over, 10 * H)
  assert.equal(stateOf(both), 'over')
  assert.deepEqual(sumCells([]), EMPTY_CELL)
  assert.deepEqual(sumCells([week1]), week1)
})

test('the matrix groups people and periods, and totals each column', () => {
  const rows: PlanRow[] = [
    row({ bucket_start: '2026-12-21', allocated_minutes: 20 * H }),
    row({ bucket_start: '2026-12-28', leave_minutes: 16 * H, available_minutes: 24 * H, leave_days: 2 }),
    row({ user_id: 'u2', full_name: 'Bram Silva', department: 'Design', bucket_start: '2026-12-21', scheduled_minutes: 20 * H, available_minutes: 20 * H, allocated_minutes: 25 * H, working_days: 5 }),
  ]
  const m = buildMatrix(rows)
  assert.deepEqual(m.buckets, ['2026-12-21', '2026-12-28'])
  assert.deepEqual(m.people.map((p) => p.name), ['Ann Fernando', 'Bram Silva'])
  assert.equal(m.people[0].cells.get('2026-12-28')!.available, 24 * H)
  assert.equal(m.totals.get('2026-12-21')!.scheduled, 60 * H)
  assert.equal(m.totals.get('2026-12-21')!.over, 5 * H)   // only Bram is over
  assert.equal(m.grand.scheduled, 100 * H)
  assert.equal(stateOf(m.people[1].total), 'over')
  assert.deepEqual(buildMatrix([]).people, [])
})

test('cross-month and cross-year buckets stay in order', () => {
  const m = buildMatrix([
    row({ bucket_start: '2027-01-04' }), row({ bucket_start: '2026-12-28' }), row({ bucket_start: '2026-11-30' }),
  ])
  assert.deepEqual(m.buckets, ['2026-11-30', '2026-12-28', '2027-01-04'])
})

test('utilisation divides totals, never averages percentages, and is not capped', () => {
  // one person 100% of 10 h, another 0% of 90 h -> 10%, not 50%
  assert.equal(pct(utilisation(10 * H, 10 * H + 90 * H)), '10%')
  assert.equal(pct(utilisation(45 * H, 40 * H)), '113%')      // overtime is shown as it is
  assert.equal(utilisationBand(utilisation(45 * H, 40 * H)), 'over')
  assert.equal(utilisationBand(utilisation(36 * H, 40 * H)), 'high')
  assert.equal(utilisationBand(utilisation(28 * H, 40 * H)), 'healthy')
  assert.equal(utilisationBand(utilisation(10 * H, 40 * H)), 'low')
  assert.equal(utilisation(10 * H, 0), null)
})

test('planned versus actual variance', () => {
  assert.deepEqual(effortVariance(20 * H, 26 * H), { minutes: 6 * H, ratio: 1.3 })
  assert.deepEqual(effortVariance(0, 5 * H), { minutes: 5 * H, ratio: null })
  assert.equal(effortVariance(10 * H, 0).minutes, -10 * H)
})

test('every state has words of its own, so colour is never the only signal', () => {
  const states = [
    cellOf({ scheduled: 0, leave: 0, planned: 0 }),
    cellOf({ scheduled: 40 * H, leave: 40 * H, planned: 0 }),
    cellOf({ scheduled: 40 * H, leave: 0, planned: 50 * H }),
    cellOf({ scheduled: 40 * H, leave: 0, planned: 36 * H }),
    cellOf({ scheduled: 40 * H, leave: 0, planned: 10 * H }),
    cellOf({ scheduled: 40 * H, leave: 0, planned: 0 }),
  ].map(stateOf)
  assert.deepEqual(states, ['non_working', 'full_leave', 'over', 'tight', 'free', 'unplanned'])
  for (const s of states) assert.ok(STATE_LABEL[s].length > 2)
  assert.ok(cellSummary(cellOf({ scheduled: 40 * H, leave: 8 * H, planned: 36 * H }), 'Ann', 'week of 21 Dec')
    .startsWith('Ann, week of 21 Dec: Overallocated.'))
  assert.equal(hours(90), 1.5)
})

test('rubbish input cannot produce NaN or a negative total', () => {
  const c = cellOf({ scheduled: Number.NaN, leave: -10, planned: Number.POSITIVE_INFINITY })
  assert.equal(c.scheduled, 0)
  assert.equal(c.leave, 0)
  assert.equal(c.planned, 0)
  assert.equal(c.available, 0)
  assert.equal(c.allocation, null)
})
