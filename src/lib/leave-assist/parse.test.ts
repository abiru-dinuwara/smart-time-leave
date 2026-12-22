// Run with:  npm test      (or  npx tsx --test src/lib/leave-assist/parse.test.ts)
//
// Parser tests: dates, working days from the employee's own schedule, reversed ranges and project events.
// The calendar used here is built by test-support.ts with the same shape the database returns.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { parseLeaveRequest, type ParseResult } from './parse'
import { todayInZone } from './dates'
import { AssistUnavailableError } from './errors'
import { HRM_PROJECT, PAY_PROJECT, context, deadlineOf, milestoneOf, type ScheduleRule } from './test-support'

// Today in these tests is Monday 30 Nov 2026. PAY's deadline is Tuesday 15 Dec 2026. 25 Dec is a company holiday.
const PAY_DEADLINE = deadlineOf(PAY_PROJECT, '2026-12-15')
const HRM_DEADLINE = deadlineOf(HRM_PROJECT, '2026-12-22')

function confirm(r: ParseResult) {
  assert.equal(r.kind, 'confirm', JSON.stringify(r))
  return r as Extract<ParseResult, { kind: 'confirm' }>
}
function clarify(r: ParseResult) {
  assert.equal(r.kind, 'clarify', JSON.stringify(r))
  return r as Extract<ParseResult, { kind: 'clarify' }>
}
function reject(r: ParseResult) {
  assert.equal(r.kind, 'reject', JSON.stringify(r))
  return r as Extract<ParseResult, { kind: 'reject' }>
}
const ctx = (o: Parameters<typeof context>[0] = {}) => context(o)

/* ---------- the established date rules ---------- */

test("'next Friday' = Friday of next week, coming Friday offered as alternative", () => {
  const r = confirm(parseLeaveRequest('annual leave next Friday', ctx()))
  assert.equal(r.draft.start_date, '2026-12-11')
  assert.equal(r.draft.end_date, '2026-12-11')
  assert.equal(r.alternatives[0].answers.startDate, '2026-12-04')
  assert.match(r.summary, /Friday 11 December 2026/)
})

test("'next Friday' said ON a Friday jumps a week; alternative is today", () => {
  const r = confirm(parseLeaveRequest('annual leave next friday', ctx({ from: '2026-12-04' })))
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
  assert.equal(r.draft.days, 6) // 24, 28, 29, 30, 31 Dec and Fri 1 Jan (25 Dec is the holiday)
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

test('half day → ask which half; afternoon → PM, 0.5 days', () => {
  clarify(parseLeaveRequest('annual half day on 9 Dec', ctx()))
  const r = confirm(parseLeaveRequest('annual leave 9 Dec afternoon', ctx()))
  assert.equal(r.draft.days, 0.5)
  assert.equal(r.draft.half, 'PM')
})

test("'today' is the company time zone date, not the server's", () => {
  assert.equal(todayInZone('Asia/Colombo', new Date('2026-11-30T20:00:00Z')), '2026-12-01')
})

/* ---------- the employee's own schedule ---------- */

const SAT_WORKING: ScheduleRule = (_d, wd) => (wd >= 1 && wd <= 6 ? [240, 240] : null)
const WED_OFF: ScheduleRule = (_d, wd) => (wd >= 1 && wd <= 5 && wd !== 3 ? [240, 240] : null)

test('Saturday is a working day for an employee who works Saturdays', () => {
  const r = confirm(parseLeaveRequest('annual leave from 4 Dec for 3 days', ctx({ rule: SAT_WORKING })))
  assert.equal(r.draft.end_date, '2026-12-07') // Fri 4, Sat 5, then Mon 7 (Sunday off)
  assert.equal(r.draft.days, 3)
})

test('a Saturday start is accepted when Saturday is a working day, refused when it is not', () => {
  assert.equal(confirm(parseLeaveRequest('annual leave 5 Dec', ctx({ rule: SAT_WORKING }))).draft.start_date, '2026-12-05')
  const q = clarify(parseLeaveRequest('annual leave 5 Dec', ctx()))
  assert.equal(q.questions[0].options![0].value, '2026-12-07')
})

test('a weekday off (Wednesday) is skipped when counting days', () => {
  const r = confirm(parseLeaveRequest('annual leave from 1 Dec for 3 days', ctx({ rule: WED_OFF })))
  assert.equal(r.draft.start_date, '2026-12-01') // Tuesday
  assert.equal(r.draft.end_date, '2026-12-04') // Tue, Thu, Fri
  assert.equal(r.draft.days, 3)
  // and a Wednesday start moves to the next working day
  assert.equal(clarify(parseLeaveRequest('annual leave 2 Dec', ctx({ rule: WED_OFF }))).questions[0].options![0].value, '2026-12-03')
})

test('a schedule change inside the request is followed date by date', () => {
  // Mon–Fri until 13 Dec; from Monday 14 Dec the employee works Tuesday–Saturday
  const changing: ScheduleRule = (d, wd) => (d < '2026-12-14' ? (wd >= 1 && wd <= 5 ? [240, 240] : null) : wd >= 2 && wd <= 6 ? [240, 240] : null)
  const r = confirm(parseLeaveRequest('annual leave from 10 Dec for 5 days', ctx({ rule: changing })))
  // Thu 10, Fri 11 | (Sat 12 and Sun 13 off) | Mon 14 now off | Tue 15, Wed 16, Thu 17
  assert.equal(r.draft.end_date, '2026-12-17')
  assert.equal(r.draft.days, 5)
})

test('a holiday inside the range is not counted and not used as the end', () => {
  const r = confirm(parseLeaveRequest('annual leave from 23 Dec for 3 days', ctx()))
  assert.equal(r.draft.start_date, '2026-12-23')
  assert.equal(r.draft.end_date, '2026-12-28') // Wed 23, Thu 24, (Fri 25 holiday), Mon 28
  assert.equal(r.draft.days, 3)
})

test("'a week' is as many working days as the employee's schedule has in a week", () => {
  assert.equal(confirm(parseLeaveRequest('annual leave from 7 Dec for a week', ctx())).draft.days, 5)
  assert.equal(confirm(parseLeaveRequest('annual leave from 7 Dec for a week', ctx({ rule: SAT_WORKING }))).draft.days, 6)
})

test('half day uses the session the schedule has; an empty session is refused', () => {
  const fridayMorningOnly: ScheduleRule = (_d, wd) => (wd === 5 ? [240, 0] : wd >= 1 && wd <= 4 ? [240, 240] : null)
  const am = confirm(parseLeaveRequest('annual leave morning of 4 Dec', ctx({ rule: fridayMorningOnly })))
  assert.equal(am.draft.half, 'AM')
  assert.equal(am.draft.days, 0.5)
  const pm = reject(parseLeaveRequest('annual leave afternoon of 4 Dec', ctx({ rule: fridayMorningOnly })))
  assert.match(pm.reason, /afternoon session/)
})

test('half day with a multi-day range is refused', () => {
  const r = reject(parseLeaveRequest('annual leave morning from 7 Dec to 9 Dec', ctx()))
  assert.match(r.reason, /single day/)
})

test('lengths are bounded: absurd or zero durations are refused, never looped', () => {
  assert.match(reject(parseLeaveRequest('annual leave from 7 Dec for 99999 days', ctx())).reason, /longer than one leave request/)
  assert.match(reject(parseLeaveRequest('annual leave from 7 Dec for 0 days', ctx())).reason, /isn't possible/)
  assert.match(reject(parseLeaveRequest('annual leave from 7 Dec for 500 working days', ctx())).reason, /longer than one leave request/)
})

test('dates beyond the loaded calendar are refused, not guessed', () => {
  const r = reject(parseLeaveRequest('annual leave 1 Jan 2031', ctx()))
  assert.match(r.reason, /further ahead/)
})

/* ---------- reversed and invalid ranges ---------- */

test('an explicitly reversed range is never swapped, shortened or turned into one day', () => {
  const r = clarify(parseLeaveRequest('annual leave 24 December 2026 to 22 December 2026', ctx()))
  const end = r.questions.find((q) => q.id === 'endDate')!
  assert.equal(end.kind, 'date')
  assert.equal(end.min, '2026-12-24')
  assert.match(end.text, /before the first day/)
  assert.ok(r.questions.some((q) => q.id === 'startDate'))
  assert.deepEqual(r.understood, ['Annual leave'])
})

test('correcting the last day gives the intended dates and keeps what was understood', () => {
  const text = 'sick leave 24 December 2026 to 22 December 2026'
  assert.equal(clarify(parseLeaveRequest(text, ctx())).understood[0], 'Sick leave')
  const r = confirm(parseLeaveRequest(text, ctx(), { endDate: '2026-12-28' }))
  assert.equal(r.draft.type, 'sick')
  assert.equal(r.draft.start_date, '2026-12-24')
  assert.equal(r.draft.end_date, '2026-12-28')
  assert.equal(r.draft.days, 2) // 24 Dec and 28 Dec (25 holiday, weekend)
})

test('correcting the first day instead keeps the written last day', () => {
  const r = confirm(parseLeaveRequest('annual leave 24 December 2026 to 22 December 2026', ctx(), { startDate: '2026-12-21' }))
  assert.equal(r.draft.start_date, '2026-12-21')
  assert.equal(r.draft.end_date, '2026-12-22')
})

test('a corrected last day that is still before the first day asks again', () => {
  clarify(parseLeaveRequest('annual leave 24 December 2026 to 22 December 2026', ctx(), { endDate: '2026-12-20' }))
})

test('without years, an end that is earlier in the same year is still asked about, not moved to next year', () => {
  const r = clarify(parseLeaveRequest('annual leave 24 Dec to 22 Dec', ctx()))
  assert.ok(r.questions.some((q) => q.id === 'endDate'))
  const same = clarify(parseLeaveRequest('annual leave 9 Dec to 3 Dec', ctx()))
  assert.ok(same.questions.some((q) => q.id === 'endDate'))
})

test('an explicit year is never reinterpreted: 2026 to an earlier 2026 date asks', () => {
  clarify(parseLeaveRequest('annual leave 24 December 2026 to 2 January 2026', ctx()))
  clarify(parseLeaveRequest('annual leave 2026-12-24 to 2026-12-22', ctx()))
})

test('a valid Dec–Jan range stays valid, with the year rule explained', () => {
  const r = confirm(parseLeaveRequest('annual leave 29 Dec to 4 Jan', ctx()))
  assert.equal(r.draft.start_date, '2026-12-29')
  assert.equal(r.draft.end_date, '2027-01-04')
  assert.ok(r.notes.some((n) => /2027/.test(n) && /No year given for the last day/.test(n)))
})

test('explicit years on both ends are used as written and add no year note', () => {
  const r = confirm(parseLeaveRequest('annual leave 29 December 2026 to 4 January 2027', ctx()))
  assert.equal(r.draft.end_date, '2027-01-04')
  assert.ok(!r.notes.some((n) => /No year/.test(n)))
})

test('a start with no year that has passed this year is read as next year, and the note says so', () => {
  const r = confirm(parseLeaveRequest('annual leave 8 Jan to 10 Jan', ctx()))
  assert.equal(r.draft.start_date, '2027-01-08')
  assert.equal(r.draft.end_date, '2027-01-10') // a Sunday: the written last day is kept as written
  assert.ok(r.notes.some((n) => /read as 2027/.test(n)))
})

test('two days in one month: "24 to 28 December"', () => {
  const r = confirm(parseLeaveRequest('annual leave 28 to 30 December', ctx()))
  assert.equal(r.draft.start_date, '2026-12-28')
  assert.equal(r.draft.end_date, '2026-12-30')
  assert.equal(r.draft.days, 3)
  const rev = clarify(parseLeaveRequest('annual leave 30 to 28 December 2026', ctx()))
  assert.ok(rev.questions.some((q) => q.id === 'endDate'))
})

test('weekday to weekday: "Monday to Friday" is the first such Friday on or after the start', () => {
  const r = confirm(parseLeaveRequest('annual leave monday to friday', ctx()))
  assert.equal(r.draft.start_date, '2026-11-30')
  assert.equal(r.draft.end_date, '2026-12-04')
  assert.equal(r.draft.days, 5)
})

test('a date that does not exist is reported, not dropped', () => {
  const r = clarify(parseLeaveRequest('annual leave 30 February 2027', ctx()))
  assert.match(r.questions[0].text, /isn't a real date/)
  const e = clarify(parseLeaveRequest('annual leave 1 Dec to 31 Nov', ctx()))
  assert.ok(e.questions.some((q) => q.id === 'endDate' && /isn't a real date/.test(q.text)))
})

test('an invalid range never reaches a confirmation, whatever the wording', () => {
  for (const text of [
    'annual leave from 24 December 2026 until 22 December 2026',
    'sick 2026-12-10 - 2026-12-08',
    'annual leave 9 Dec to 3 Dec for 2 days',
  ]) {
    const r = parseLeaveRequest(text, ctx())
    assert.notEqual(r.kind, 'confirm', text)
  }
})

/* ---------- project deadlines and milestones ---------- */

const RELEASE = milestoneOf(PAY_PROJECT, 1, 'release', 'Release 2.0', '2026-12-18') // Friday

test("'after the PAY deadline' counts from the project deadline and shows the event", () => {
  const r = confirm(parseLeaveRequest('annual leave after the PAY deadline', ctx()))
  assert.equal(r.draft.start_date, '2026-12-16')
  assert.equal(r.event?.kind, 'deadline')
  assert.equal(r.event?.date, '2026-12-15')
  assert.equal(r.event?.code, 'PAY')
})

test("'after the PAY release' counts from the release milestone, which is not the deadline", () => {
  const r = confirm(parseLeaveRequest('annual leave after the PAY release for 2 days', ctx({ events: [PAY_DEADLINE, RELEASE] })))
  assert.equal(r.event?.kind, 'release')
  assert.equal(r.event?.name, 'Release 2.0')
  assert.equal(r.event?.kindLabel, 'Release')
  assert.equal(r.event?.date, '2026-12-18')
  assert.equal(r.draft.start_date, '2026-12-21') // next working day after Fri 18 Dec — not 16 Dec (deadline + 1)
  assert.equal(r.draft.end_date, '2026-12-22')
})

test('release and deadline on the same project give different results', () => {
  const events = [PAY_DEADLINE, RELEASE]
  const dl = confirm(parseLeaveRequest('annual leave after the PAY deadline', ctx({ events })))
  const rel = confirm(parseLeaveRequest('annual leave after the PAY release', ctx({ events })))
  assert.notEqual(dl.draft.start_date, rel.draft.start_date)
})

test('a project with only a deadline: asking for its release is a question, never the deadline', () => {
  const r = clarify(parseLeaveRequest('annual leave after the PAY release', ctx({ events: [PAY_DEADLINE] })))
  const dateQ = r.questions.find((q) => q.id === 'startDate')!
  assert.equal(dateQ.kind, 'date')
  assert.match(dateQ.text, /couldn't find an upcoming PAY release/)
  assert.match(dateQ.text, /won't use a different date/)
  // other available events are offered as an explicit choice, never applied by itself
  const choice = r.questions.find((q) => q.id === 'event')!
  assert.deepEqual(choice.options!.map((o) => o.value), [PAY_DEADLINE.id])
})

test('a project with no dated events at all still reads "the PAY release" as PAY and asks for a date', () => {
  const r = clarify(parseLeaveRequest('annual leave after the PAY release', ctx({ events: [HRM_DEADLINE], projects: [PAY_PROJECT, HRM_PROJECT] })))
  assert.match(r.questions.find((q) => q.id === 'startDate')!.text, /PAY release/)
  assert.equal(r.questions.find((q) => q.id === 'event')!.options!.length, 1) // only HRM's own deadline, offered, not applied
})

test('the employee can explicitly choose another event, and the preview names it', () => {
  const r = confirm(parseLeaveRequest('annual leave after the PAY release', ctx({ events: [PAY_DEADLINE] }), { event: PAY_DEADLINE.id }))
  assert.equal(r.event?.kind, 'deadline')
  assert.equal(r.event?.kindLabel, 'Project deadline')
  assert.equal(r.draft.start_date, '2026-12-16')
})

test('providing a date answers a missing release without any event', () => {
  const r = confirm(parseLeaveRequest('annual leave after the PAY release', ctx({ events: [PAY_DEADLINE] }), { startDate: '2026-12-21' }))
  assert.equal(r.draft.start_date, '2026-12-21')
  assert.equal(r.event, undefined)
})

test('several releases → ask which; the answer decides', () => {
  const release2 = milestoneOf(PAY_PROJECT, 2, 'release', 'Hotfix release', '2026-12-30')
  const events = [PAY_DEADLINE, RELEASE, release2]
  const q = clarify(parseLeaveRequest('annual leave after the PAY release', ctx({ events })))
  assert.deepEqual(q.questions[0].options!.map((o) => o.value), [RELEASE.id, release2.id])
  const r = confirm(parseLeaveRequest('annual leave after the PAY release', ctx({ events }), { event: release2.id }))
  assert.equal(r.event?.name, 'Hotfix release')
  assert.equal(r.draft.start_date, '2026-12-31') // the next working day after Wed 30 Dec
})

test("the milestone's own name narrows several releases", () => {
  const release2 = milestoneOf(PAY_PROJECT, 2, 'release', 'Hotfix release', '2026-12-30')
  const r = confirm(parseLeaveRequest('annual leave after the PAY hotfix release', ctx({ events: [RELEASE, release2] })))
  assert.equal(r.event?.name, 'Hotfix release')
})

test('releases of two projects → ask which; a named project settles it', () => {
  const hrmRelease = milestoneOf(HRM_PROJECT, 3, 'release', 'HR Portal release', '2026-12-24')
  const events = [RELEASE, hrmRelease]
  const projects = [PAY_PROJECT, HRM_PROJECT]
  clarify(parseLeaveRequest('annual leave after the release', ctx({ events, projects })))
  const r = confirm(parseLeaveRequest('annual leave after the hrm release', ctx({ events, projects })))
  assert.equal(r.event?.code, 'HRM')
})

test('two projects and no project named → ask which deadline; answer resolves it', () => {
  const events = [PAY_DEADLINE, HRM_DEADLINE]
  const projects = [PAY_PROJECT, HRM_PROJECT]
  const r = clarify(parseLeaveRequest('annual leave after the deadline', ctx({ events, projects })))
  assert.deepEqual(r.questions[0].options!.map((o) => o.value), [PAY_DEADLINE.id, HRM_DEADLINE.id])
  const c = confirm(parseLeaveRequest('annual leave after the deadline', ctx({ events, projects }), { event: HRM_DEADLINE.id }))
  assert.equal(c.draft.start_date, '2026-12-23')
})

test('project named by name narrows to that project', () => {
  const r = confirm(parseLeaveRequest('annual leave after the hr portal deadline', ctx({ events: [PAY_DEADLINE, HRM_DEADLINE], projects: [PAY_PROJECT, HRM_PROJECT] })))
  assert.equal(r.draft.start_date, '2026-12-23')
})

test('the offset follows the employee’s working days, not Monday–Friday', () => {
  // PAY deadline Tue 15 Dec; "2 days after" with a Wednesday off: Thu 17 (day 1), Fri 18 (day 2)
  const r = confirm(parseLeaveRequest('annual leave 2 days after the PAY deadline', ctx({ rule: WED_OFF })))
  assert.equal(r.draft.start_date, '2026-12-18')
  // Saturday working: Wed 16, Thu 17 → with a Saturday-working week and the deadline on Fri 18
  const fri = milestoneOf(PAY_PROJECT, 4, 'release', 'Release', '2026-12-18')
  const s = confirm(parseLeaveRequest('annual leave after the PAY release', ctx({ rule: SAT_WORKING, events: [fri] })))
  assert.equal(s.draft.start_date, '2026-12-19') // Saturday is the next working day
})

test('before an event: leave ends the working day before it', () => {
  const r = confirm(parseLeaveRequest('annual leave before the deadline for 2 days', ctx()))
  assert.equal(r.draft.end_date, '2026-12-14')
  assert.equal(r.draft.start_date, '2026-12-11')
})

test("'a couple of days after the deadline' → ask which start date (not read again as a duration)", () => {
  const r = clarify(parseLeaveRequest('annual leave a couple of days after the deadline', ctx()))
  assert.deepEqual(r.questions.map((q) => q.id), ['startDate'])
  assert.deepEqual(r.questions[0].options!.map((o) => o.value), ['2026-12-17', '2026-12-18'])
})

test('no upcoming project date at all → ask for a date', () => {
  const r = clarify(parseLeaveRequest('annual leave after the deadline', ctx({ events: [] })))
  assert.equal(r.questions[0].kind, 'date')
})

test('events that could not be loaded stop only requests that need them', () => {
  assert.throws(() => parseLeaveRequest('annual leave after the PAY deadline', ctx({ events: null })), AssistUnavailableError)
  assert.equal(parseLeaveRequest('annual leave next friday', ctx({ events: null })).kind, 'confirm')
})

test('past milestones are not offered', () => {
  const old = milestoneOf(PAY_PROJECT, 5, 'release', 'Old release', '2026-10-01')
  const r = clarify(parseLeaveRequest('annual leave after the PAY release', ctx({ events: [old, PAY_DEADLINE] })))
  assert.match(r.questions.find((q) => q.id === 'startDate')!.text, /last one/)
})
