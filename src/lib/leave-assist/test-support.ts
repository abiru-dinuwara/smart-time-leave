// Test helpers only (not imported by the app).
//
// buildCalendar() makes the data that leave_assist_calendar() returns, from a per-date schedule rule.
// fakePreview() is a small stand-in for leave_request_preview(): it follows the same rules (a day
// counts when it is scheduled and not a holiday; a half day is 0.5 when that session has working time;
// each calendar year gets its own allowance, approved and pending days). The real database functions are
// tested in supabase/tests/98_update_0018_tests.sql; these helpers only let the TypeScript tests
// exercise the assistant around them.

import { addDays, weekdayOf, type ISODate } from './dates'
import { WorkCalendar, type CalendarData } from './calendar'
import type { DatedEvent } from './events'
import type { LeaveDraft, ParseContext } from './parse'

/** minutes of [morning, afternoon] for a date, or null when the schedule has no work that day */
export type ScheduleRule = (date: ISODate, weekday: number) => [number, number] | null

/** Monday–Friday, 4 h + 4 h. weekday: 0 = Sunday … 6 = Saturday. */
export const MON_FRI: ScheduleRule = (_d, wd) => (wd >= 1 && wd <= 5 ? [240, 240] : null)

export interface CalendarOptions {
  from?: ISODate
  days?: number
  rule?: ScheduleRule
  holidays?: { date: ISODate; name: string }[]
  policies?: CalendarData['policies']
}

export const DEFAULT_POLICIES: CalendarData['policies'] = [
  { type: 'annual', days_per_year: 14 },
  { type: 'sick', days_per_year: 7 },
  { type: 'casual', days_per_year: 7 },
  { type: 'unpaid', days_per_year: null },
  { type: 'compassionate', days_per_year: 3 },
]

export function calendarData(o: CalendarOptions = {}): CalendarData {
  const from = o.from ?? '2026-11-30' // a Monday
  const days = o.days ?? 730
  const rule = o.rule ?? MON_FRI
  const to = addDays(from, days - 1)
  const scheduled: CalendarData['scheduled'] = []
  for (let i = 0; i < days; i++) {
    const d = addDays(from, i)
    const s = rule(d, weekdayOf(d))
    if (s) scheduled.push([d, s[0], s[1]])
  }
  return { from, to, scheduled, holidays: o.holidays ?? [{ date: '2026-12-25', name: 'Christmas Day' }], policies: o.policies ?? DEFAULT_POLICIES }
}

export const buildCalendar = (o: CalendarOptions = {}) => new WorkCalendar(calendarData(o))

export const PAY_PROJECT = { id: '11111111-1111-4111-8111-111111111111', code: 'PAY', name: 'Payroll Revamp' }
export const HRM_PROJECT = { id: '22222222-2222-4222-8222-222222222222', code: 'HRM', name: 'HR Portal' }

export const deadlineOf = (p: typeof PAY_PROJECT, date: ISODate): DatedEvent => ({
  id: `deadline:${p.id}`, projectId: p.id, code: p.code, projectName: p.name, kind: 'deadline', name: 'Project deadline', date,
})

export const milestoneOf = (
  p: typeof PAY_PROJECT, n: number, kind: DatedEvent['kind'], name: string, date: ISODate,
): DatedEvent => ({
  id: `milestone:${String(n).padStart(8, '0')}-0000-4000-8000-000000000000`, projectId: p.id, code: p.code, projectName: p.name, kind, name, date,
})

export function context(o: CalendarOptions & { events?: DatedEvent[] | null; projects?: typeof PAY_PROJECT[] } = {}): ParseContext {
  const calendar = buildCalendar(o)
  return {
    today: calendar.from,
    calendar,
    events: o.events === undefined ? [deadlineOf(PAY_PROJECT, '2026-12-15')] : o.events,
    projects: o.projects ?? [PAY_PROJECT],
  }
}

/** allowance per leave type and year: allocated (null = unlimited), approved and pending days already used */
export type Used = Record<string, Record<number, { allocated?: number | null; approved?: number; pending?: number }>>

/** What leave_request_preview() would answer for a draft, from the calendar and the days already used. */
export function fakePreview(cal: WorkCalendar, draft: LeaveDraft, used: Used = {}): unknown {
  const policy = cal.policy(draft.type)
  const startYear = Number(draft.start_date.slice(0, 4))
  const endYear = Number(draft.end_date.slice(0, 4))
  const years = []
  let total = 0
  for (let y = startYear; y <= endYear; y++) {
    let requested: number
    if (draft.half !== 'none') requested = draft.days
    else requested = cal.countWorkingDays(draft.start_date, draft.end_date, y)
    total += requested
    const u = used[draft.type]?.[y] ?? {}
    const allocated = u.allocated !== undefined ? u.allocated : policy ?? null
    const approved = u.approved ?? 0
    const pending = u.pending ?? 0
    years.push({
      year: y,
      unlimited: allocated === null,
      allocated,
      approved,
      pending,
      requested,
      remaining_after: allocated === null ? null : allocated - approved - pending - requested,
    })
  }
  return { error: null, days: total, minutes: 0, zero_session: false, non_working: [], holidays: [], years }
}
