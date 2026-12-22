// Date helpers that work on plain "YYYY-MM-DD" strings.
// We never store a leave date as a JS Date with a time, because converting
// between UTC and Asia/Colombo (UTC+5:30) can silently shift a day.
//
// Nothing here knows which days are working days. That comes only from the
// employee's own schedule (see calendar.ts), never from an assumed Monday–Friday week.

export type ISODate = string // "2026-12-11"

const WEEKDAYS = ['sunday', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday']
const MONTHS = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december']

/** Today's date as the *employee* sees it, in their own timezone. */
export function todayInZone(timeZone: string, now: Date = new Date()): ISODate {
  // en-CA formats as YYYY-MM-DD
  return new Intl.DateTimeFormat('en-CA', { timeZone, year: 'numeric', month: '2-digit', day: '2-digit' }).format(now)
}

function toUTC(d: ISODate): Date {
  const [y, m, day] = d.split('-').map(Number)
  return new Date(Date.UTC(y, m - 1, day))
}

function fromUTC(d: Date): ISODate {
  return d.toISOString().slice(0, 10)
}

export function addDays(d: ISODate, n: number): ISODate {
  const x = toUTC(d)
  x.setUTCDate(x.getUTCDate() + n)
  return fromUTC(x)
}

/** Whole days from a to b (negative when b is earlier). */
export function daysBetween(a: ISODate, b: ISODate): number {
  return Math.round((toUTC(b).getTime() - toUTC(a).getTime()) / 86_400_000)
}

/** 0 = Sunday … 6 = Saturday */
export function weekdayOf(d: ISODate): number {
  return toUTC(d).getUTCDay()
}

export function weekdayIndex(name: string): number {
  return WEEKDAYS.findIndex((w) => w.startsWith(name.toLowerCase().slice(0, 3)))
}

export function monthIndex(name: string): number {
  return MONTHS.findIndex((m) => m.startsWith(name.toLowerCase().slice(0, 3)))
}

export function isValidISO(d: unknown): d is ISODate {
  if (typeof d !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(d)) return false
  return fromUTC(toUTC(d)) === d // rejects 2026-02-30
}

export function makeISO(year: number, monthIdx: number, day: number): ISODate | null {
  if (!Number.isInteger(year) || year < 1000 || year > 9999) return null
  const d = `${year}-${String(monthIdx + 1).padStart(2, '0')}-${String(day).padStart(2, '0')}`
  return isValidISO(d) ? d : null
}

/** Monday of the week containing d (weeks run Monday–Sunday). */
export function mondayOf(d: ISODate): ISODate {
  const w = weekdayOf(d)
  return addDays(d, w === 0 ? -6 : 1 - w)
}

/** "Friday 11 December 2026" — always shown to the user before anything is saved. */
export function formatLong(d: ISODate): string {
  return new Intl.DateTimeFormat('en-GB', {
    weekday: 'long', day: 'numeric', month: 'long', year: 'numeric', timeZone: 'UTC',
  }).format(toUTC(d)).replace(',', '')
}
