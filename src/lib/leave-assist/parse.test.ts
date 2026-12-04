// Run with:  npx tsx --test src/lib/leave-assist/parse.test.ts
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { parseLeaveRequest, type DatedEvent, type ParseContext, type ParseResult } from './parse'
import { todayInZone } from './dates'

const PAY: DatedEvent = { id: 'p1', code: 'PAY', name: 'Payroll Revamp', date: '2026-12-15' } // Tuesday
const HRM: DatedEvent = { id: 'p2', code: 'HRM', name: 'HR Portal', date: '2026-12-22' }

const ctx = (today = '2026-11-30', events: DatedEvent[] = [PAY]): ParseContext => ({
  today, // Monday
  holidays: new Set(['2026-12-25']),
  events,
  balance: { annual: 14, sick: 7, casual: 2, unpaid: null, compassionate: 3 },
})

function confirm(r: ParseResult) {
  assert.equal(r.kind, 'confirm', JSON.stringify(r))
  return r as Extract<ParseResult, { kind: 'confirm' }>
}
function clarify(r: ParseResult) {
  assert.equal(r.kind, 'clarify', JSON.stringify(r))
  return r as Extract<ParseResult, { kind: 'clarify' }>
}

test("'next Friday' = Friday of next week, coming Friday offered as alternative", () => {
  const r = confirm(parseLeaveRequest('annual leave next Friday', ctx()))
  assert.equal(r.draft.start_date, '2026-12-11')
  assert.equal(r.draft.end_date, '2026-12-11')
  assert.equal(r.alternatives[0].answers.startDate, '2026-12-04')
  assert.match(r.summary, /Friday 11 December 2026/)
})

test("'next Friday' said ON a Friday jumps a week; alternative is today", () => {
  const r = confirm(parseLeaveRequest('annual leave next friday', ctx('2026-12-04')))
  assert.equal(r.draft.start_date, '2026-12-11')
  assert.equal(r.alternatives[0].answers.startDate, '2026-12-04')
})

test("'this Friday' = coming Friday, no alternative", () => {
  const r = confirm(parseLeaveRequest('annual leave this friday', ctx()))
  assert.equal(r.draft.start_date, '2026-12-04')
  assert.equal(r.alternatives.length, 0)
})

test('missing leave type → ask; answer resolves it', () => {
  const q = clarify(parseLeaveRequest('next friday off', ctx()))
  assert.deepEqual(q.questions.map((x) => x.id), ['leaveType'])
  assert.equal(confirm(parseLeaveRequest('next friday off', ctx(), { leaveType: 'casual' })).draft.type, 'casual')
})

test('app leave types are detected', () => {
  assert.equal(confirm(parseLeaveRequest('unpaid leave tomorrow', ctx())).draft.type, 'unpaid')
  assert.equal(confirm(parseLeaveRequest('funeral on 3 Dec', ctx())).draft.type, 'compassionate')
})

test("'day after tomorrow' is not read as 'tomorrow'", () => {
  assert.equal(confirm(parseLeaveRequest('casual leave day after tomorrow', ctx())).draft.start_date, '2026-12-02')
})

test("'a couple of days after the deadline' → ask which start date", () => {
  const r = clarify(parseLeaveRequest('annual leave a couple of days after the deadline', ctx()))
  const q = r.questions.find((x) => x.id === 'startDate')!
  assert.deepEqual(q.options!.map((o) => o.value), ['2026-12-17', '2026-12-18'])
})

test("'after the PAY release' with no offset → next working day after the deadline", () => {
  const r = confirm(parseLeaveRequest('annual leave after the PAY release for 2 days', ctx()))
  assert.equal(r.draft.start_date, '2026-12-16')
  assert.equal(r.draft.end_date, '2026-12-17')
})

test('two projects and no project named → ask which deadline; answer resolves it', () => {
  const r = clarify(parseLeaveRequest('annual leave after the deadline', ctx(undefined, [PAY, HRM])))
  assert.deepEqual(r.questions[0].options!.map((o) => o.value), ['p1', 'p2'])
  const c = confirm(parseLeaveRequest('annual leave after the deadline', ctx(undefined, [PAY, HRM]), { event: 'p2' }))
  assert.equal(c.draft.start_date, '2026-12-23')
})

test('project named by name narrows to that project', () => {
  const r = confirm(parseLeaveRequest('annual leave after the hr portal deadline', ctx(undefined, [PAY, HRM])))
  assert.equal(r.draft.start_date, '2026-12-23')
})

test('2 days before the deadline → leave ends the working day before it', () => {
  const r = confirm(parseLeaveRequest('annual leave before the deadline for 2 days', ctx()))
  assert.equal(r.draft.end_date, '2026-12-14')
  assert.equal(r.draft.start_date, '2026-12-11')
})

test('no upcoming project deadline → ask for a date', () => {
  const r = clarify(parseLeaveRequest('annual leave after the release', ctx(undefined, [])))
  assert.equal(r.questions[0].kind, 'date')
})

test("'a few days' → ask how many", () => {
  const r = clarify(parseLeaveRequest('vacation from 14 Dec for a few days', ctx()))
  assert.deepEqual(r.questions[0].options!.map((o) => o.value), ['2', '3', '4'])
})

test('11/12: past reading dropped; 12/03/2027: both readings future → ask', () => {
  assert.equal(confirm(parseLeaveRequest('annual leave 11/12', ctx())).draft.start_date, '2026-12-11')
  assert.equal(clarify(parseLeaveRequest('annual leave 12/03/2027', ctx())).questions[0].options!.length, 2)
})

test('range across a holiday and the year end counts working days only', () => {
  const r = confirm(parseLeaveRequest('annual leave 24 Dec to 2 Jan', ctx()))
  assert.equal(r.draft.end_date, '2027-01-02')
  assert.equal(r.draft.days, 6)
})

test('date without a year that has passed → next year, with a note', () => {
  const r = confirm(parseLeaveRequest('annual leave 5 March', ctx()))
  assert.equal(r.draft.start_date, '2027-03-05')
  assert.ok(r.notes.some((n) => /2027/.test(n)))
})

test('weekend or holiday start → ask to move to the next working day', () => {
  assert.equal(clarify(parseLeaveRequest('annual leave 25 December', ctx())).questions[0].options![0].value, '2026-12-28')
})

test('recurring → refuse', () => {
  assert.equal(parseLeaveRequest('annual leave every friday', ctx()).kind, 'reject')
})

test('past date → refuse (the app only allows today or later)', () => {
  assert.equal(parseLeaveRequest('sick leave 2026-11-27', ctx()).kind, 'reject')
})

test('more than the balance → refuse and suggest what fits; no-limit types pass', () => {
  const r = parseLeaveRequest('casual leave from 7 Dec for 5 days', ctx())
  assert.equal(r.kind, 'reject')
  if (r.kind === 'reject') assert.match(r.suggestion!, /2 days/)
  assert.equal(parseLeaveRequest('unpaid leave from 7 Dec for 5 days', ctx()).kind, 'confirm')
})

test('half day → ask which half; afternoon → PM, 0.5 days', () => {
  clarify(parseLeaveRequest('annual half day on 9 Dec', ctx()))
  const r = confirm(parseLeaveRequest('annual leave 9 Dec afternoon', ctx()))
  assert.equal(r.draft.days, 0.5)
  assert.equal(r.draft.half, 'PM')
})

test("'today' is the company time zone date, not the server's", () => {
  assert.equal(todayInZone('Asia/Colombo', new Date('2026-11-30T20:00:00Z')), '2026-12-01')
})
