import test from 'node:test'
import assert from 'node:assert/strict'
import { hitsLeave, suggestionWarnings, type DayContext } from './warnings'

const ctx: DayContext = { work_day: true, holiday: null, day_start_min: 540, break_start_min: 780, break_end_min: 840, day_end_min: 1080, leave_sessions: [] }
const base = { id: 's1', start_time: '10:00:00', end_time: '11:00:00', suggested_project_id: 'p1', candidate_project_ids: [] as string[], self_response: 'accepted', event_title: 'Sync' }
const codes = (w: ReturnType<typeof suggestionWarnings>) => w.map((x) => x.code)

test('a clean suggestion has no warnings', () => assert.deepEqual(suggestionWarnings(base, ctx, [], []), []))

test('no project / several candidate projects block accepting until the person chooses; a chosen project clears it', () => {
  assert.deepEqual(codes(suggestionWarnings({ ...base, suggested_project_id: null }, ctx, [], [])), ['no_project'])
  assert.deepEqual(codes(suggestionWarnings({ ...base, suggested_project_id: null, candidate_project_ids: ['a', 'b'] }, ctx, [], [])), ['ambiguous_project'])
  assert.deepEqual(suggestionWarnings({ ...base, suggested_project_id: null }, ctx, [], [], { project_id: 'p9' }), [])
})

test('overlap with an existing timesheet entry or another pending suggestion blocks (never double counted)', () => {
  const w = suggestionWarnings(base, ctx, [{ start_time: '10:30:00', end_time: '12:00:00' }], [{ id: 's2', start_time: '09:30', end_time: '10:15', event_title: 'Other' }])
  assert.deepEqual(codes(w), ['entry_overlap', 'suggestion_overlap']); assert.ok(w.every((x) => x.level === 'block'))
  assert.deepEqual(codes(suggestionWarnings(base, ctx, [{ start_time: '11:00:00', end_time: '12:00:00' }], [])), []) // touching is not overlapping
  assert.deepEqual(codes(suggestionWarnings(base, ctx, [], [{ id: 's1', start_time: '10:00', end_time: '11:00', event_title: 'self' }])), []) // itself is ignored
})

test('editing the times re-checks against the edited values', () => {
  const entries = [{ start_time: '10:30:00', end_time: '12:00:00' }]
  assert.deepEqual(codes(suggestionWarnings(base, ctx, entries, [], { start_time: '09:00', end_time: '10:00' })), [])
})

test('approved leave: AM leave blocks a morning meeting, not an afternoon one; full day blocks everything', () => {
  const am = { ...ctx, leave_sessions: ['AM' as const] }
  assert.deepEqual(codes(suggestionWarnings(base, am, [], [])), ['leave'])
  assert.deepEqual(codes(suggestionWarnings({ ...base, start_time: '15:00', end_time: '16:00' }, am, [], [])), [])
  assert.deepEqual(codes(suggestionWarnings({ ...base, start_time: '15:00', end_time: '16:00' }, { ...ctx, leave_sessions: ['full'] }, [], [])), ['leave'])
  assert.equal(hitsLeave(840, 900, 'PM', ctx), true); assert.equal(hitsLeave(840, 900, 'AM', ctx), false)
})

test('schedule: outside hours, break, non-working day and holiday are warnings (review), not blocks', () => {
  const out = suggestionWarnings({ ...base, start_time: '07:00', end_time: '08:00' }, ctx, [], [])
  assert.deepEqual([codes(out), out[0].level], [['outside_hours'], 'warn'])
  assert.deepEqual(codes(suggestionWarnings({ ...base, start_time: '13:00', end_time: '13:30' }, ctx, [], [])), ['break'])
  assert.deepEqual(codes(suggestionWarnings(base, { ...ctx, work_day: false }, [], [])), ['not_work_day'])
  assert.match(suggestionWarnings(base, { ...ctx, work_day: false, holiday: 'Poya Day' }, [], [])[0].text, /Poya Day/)
})

test('unconfirmed attendance and later calendar changes are surfaced; the entry is stated to be untouched', () => {
  assert.deepEqual(codes(suggestionWarnings({ ...base, self_response: 'tentative' }, ctx, [], [])), ['unconfirmed'])
  const ch = suggestionWarnings({ ...base, source_change: { kind: 'changed', start: '12:00', end: '12:45' } }, ctx, [], [])
  assert.deepEqual(codes(ch), ['changed']); assert.match(ch[0].text, /not changed/)
  assert.deepEqual(codes(suggestionWarnings({ ...base, source_change: { kind: 'cancelled' } }, ctx, [], [])), ['cancelled'])
})
