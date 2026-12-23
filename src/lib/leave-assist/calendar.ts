// The employee's own working calendar, as the database works it out.
//
// public.leave_assist_calendar() (migration 0018) builds this from the same functions the leave
// workflow uses: get_employee_work_schedule() evaluated for every date (company schedule or the
// employee's effective-dated override), employee_session_minutes() for half days, and the company
// holidays. A date is a working day when the schedule includes that weekday on that date and it is
// not a holiday — exactly is_work_day(). Nothing in the assistant assumes Saturday and Sunday are
// days off.
//
// The assistant only uses this to FIND dates ("next working day", "3 working days after …", the
// end of "for 4 days"). The amounts and balances it shows come from leave_request_preview(), and
// submitting the form still runs every database check.
//
// Every walk stays inside the calendar's window and stops with CalendarRangeError at its edge, so
// no input can make the assistant loop for long.

import { type ISODate, addDays, daysBetween, isValidISO } from './dates'
import { AssistUnavailableError } from './errors'

export interface CalendarData {
  from: ISODate
  to: ISODate
  /** [date, morning minutes, afternoon minutes] for every date whose weekday is in the schedule (holidays included) */
  scheduled: [ISODate, number, number][]
  holidays: { date: ISODate; name: string }[]
  /** leave allowances as configured; days_per_year null = explicitly unlimited */
  policies: { type: string; days_per_year: number | null }[]
}

export type SessionHalf = 'none' | 'AM' | 'PM'

/** A date outside the window the assistant has loaded (it never guesses beyond it). */
export class CalendarRangeError extends Error {
  constructor(public readonly date: ISODate, public readonly side: 'before' | 'after', public readonly from: ISODate, public readonly to: ISODate) {
    super(`${date} is outside the loaded calendar (${from} to ${to}).`)
    this.name = 'CalendarRangeError'
  }
}

/** Largest window the database function will return (and the assistant will accept). */
export const MAX_CALENDAR_DAYS = 800

const isInt = (n: unknown): n is number => typeof n === 'number' && Number.isInteger(n) && n >= 0 && n <= 1440

/** Checks the database's answer. Anything unexpected means "unavailable", never a default schedule. */
export function readCalendarData(raw: unknown): CalendarData {
  const bad = (why: string): never => {
    throw new AssistUnavailableError(`Your working schedule came back in an unexpected form (${why}), so I can't work out dates reliably.`, 'calendar')
  }
  if (!raw || typeof raw !== 'object') return bad('no data')
  const r = raw as Record<string, unknown>
  if (!isValidISO(r.from) || !isValidISO(r.to)) return bad('bad dates')
  const span = daysBetween(r.from, r.to)
  if (span < 0 || span >= MAX_CALENDAR_DAYS) return bad('bad range')
  if (!Array.isArray(r.scheduled) || !Array.isArray(r.holidays) || !Array.isArray(r.policies)) return bad('missing lists')
  const scheduled: CalendarData['scheduled'] = []
  for (const s of r.scheduled) {
    if (!Array.isArray(s) || s.length !== 3 || !isValidISO(s[0]) || !isInt(s[1]) || !isInt(s[2]) || s[0] < r.from || s[0] > r.to) return bad('bad schedule row')
    scheduled.push([s[0], s[1], s[2]])
  }
  const holidays: CalendarData['holidays'] = []
  for (const h of r.holidays) {
    const o = h as Record<string, unknown> | null
    if (!o || !isValidISO(o.date) || typeof o.name !== 'string') return bad('bad holiday row')
    holidays.push({ date: o.date, name: o.name })
  }
  const policies: CalendarData['policies'] = []
  for (const p of r.policies) {
    const o = p as Record<string, unknown> | null
    if (!o || typeof o.type !== 'string') return bad('bad allowance row')
    const d = o.days_per_year
    if (d !== null && !(typeof d === 'number' && Number.isFinite(d) && d >= 0)) return bad('bad allowance row')
    policies.push({ type: o.type, days_per_year: d as number | null })
  }
  return { from: r.from, to: r.to, scheduled, holidays, policies }
}

export class WorkCalendar {
  readonly from: ISODate
  readonly to: ISODate
  private readonly sched = new Map<ISODate, [number, number]>()
  private readonly hol = new Map<ISODate, string>()

  constructor(readonly data: CalendarData) {
    this.from = data.from
    this.to = data.to
    for (const [d, am, pm] of data.scheduled) this.sched.set(d, [am, pm])
    for (const h of data.holidays) this.hol.set(h.date, h.name)
  }

  covers(d: ISODate): boolean {
    return d >= this.from && d <= this.to
  }

  private need(d: ISODate): void {
    if (d < this.from) throw new CalendarRangeError(d, 'before', this.from, this.to)
    if (d > this.to) throw new CalendarRangeError(d, 'after', this.from, this.to)
  }

  /** The schedule includes this weekday on this date (a holiday does not change that). */
  isScheduled(d: ISODate): boolean {
    this.need(d)
    return this.sched.has(d)
  }

  holidayName(d: ISODate): string | undefined {
    this.need(d)
    return this.hol.get(d)
  }

  /** Working day = scheduled and not a company holiday (the workflow's is_work_day). */
  isWorking(d: ISODate): boolean {
    this.need(d)
    return this.sched.has(d) && !this.hol.has(d)
  }

  /** Scheduled minutes of the requested session on a date (0 when it is not a working day). */
  sessionMinutes(d: ISODate, half: SessionHalf): number {
    this.need(d)
    const s = this.sched.get(d)
    if (!s || this.hol.has(d)) return 0
    return half === 'AM' ? s[0] : half === 'PM' ? s[1] : s[0] + s[1]
  }

  /** The first working day on or after d. */
  nextWorkingDay(d: ISODate): ISODate {
    let x = d
    for (;;) {
      if (this.isWorking(x)) return x
      x = addDays(x, 1)
    }
  }

  /** Moves n working days forward (n > 0) or back (n < 0) from d; d itself is not counted. */
  addWorkingDays(d: ISODate, n: number): ISODate {
    this.need(d)
    let x = d
    const step = n >= 0 ? 1 : -1
    let left = Math.abs(Math.trunc(n))
    while (left > 0) {
      x = addDays(x, step)
      if (this.isWorking(x)) left--
    }
    return x
  }

  /** Last day after taking `days` working days starting at `start` (the first working day counts as day 1). */
  endAfterWorkingDays(start: ISODate, days: number): ISODate {
    return this.addWorkingDays(this.nextWorkingDay(start), Math.max(0, Math.trunc(days) - 1))
  }

  /** Working days from start to end inclusive, optionally only those in one calendar year. */
  countWorkingDays(start: ISODate, end: ISODate, year?: number): number {
    if (end < start) return 0
    if (daysBetween(start, end) > MAX_CALENDAR_DAYS) throw new CalendarRangeError(end, 'after', this.from, this.to)
    let n = 0
    for (let x = start; x <= end; x = addDays(x, 1)) {
      if (year !== undefined && Number(x.slice(0, 4)) !== year) continue
      if (this.isWorking(x)) n++
    }
    return n
  }

  /** How many weekdays the schedule includes in the seven days from `anchor` (holidays ignored): "a week" of leave. */
  scheduledPerWeek(anchor: ISODate): number {
    let n = 0
    for (let i = 0; i < 7; i++) if (this.isScheduled(addDays(anchor, i))) n++
    return n
  }

  /** Allowance configured for a leave type: a number, null (explicitly unlimited) or undefined (no allowance data). */
  policy(type: string): number | null | undefined {
    const p = this.data.policies.find((x) => x.type === type)
    return p ? p.days_per_year : undefined
  }
}
