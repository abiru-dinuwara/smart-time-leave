// Date helpers that work on plain "YYYY-MM-DD" strings.
// We never store a leave date as a JS Date with a time, because converting
// between UTC and Asia/Colombo (UTC+5:30) can silently shift a day.

export type ISODate = string; // "2026-12-11"

const WEEKDAYS = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"];
const MONTHS = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"];

/** Today's date as the *employee* sees it, in their own timezone. */
export function todayInZone(timeZone: string, now: Date = new Date()): ISODate {
  // en-CA formats as YYYY-MM-DD
  return new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit" }).format(now);
}

function toUTC(d: ISODate): Date {
  const [y, m, day] = d.split("-").map(Number);
  return new Date(Date.UTC(y, m - 1, day));
}

function fromUTC(d: Date): ISODate {
  return d.toISOString().slice(0, 10);
}

export function addDays(d: ISODate, n: number): ISODate {
  const x = toUTC(d);
  x.setUTCDate(x.getUTCDate() + n);
  return fromUTC(x);
}

/** 0 = Sunday … 6 = Saturday */
export function weekdayOf(d: ISODate): number {
  return toUTC(d).getUTCDay();
}

export function weekdayIndex(name: string): number {
  return WEEKDAYS.findIndex((w) => w.startsWith(name.toLowerCase().slice(0, 3)));
}

export function monthIndex(name: string): number {
  return MONTHS.findIndex((m) => m.startsWith(name.toLowerCase().slice(0, 3)));
}

export function isValidISO(d: string): boolean {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(d)) return false;
  return fromUTC(toUTC(d)) === d; // rejects 2026-02-30
}

export function makeISO(year: number, monthIdx: number, day: number): ISODate | null {
  const d = `${year}-${String(monthIdx + 1).padStart(2, "0")}-${String(day).padStart(2, "0")}`;
  return isValidISO(d) ? d : null;
}

export function isWeekend(d: ISODate): boolean {
  const w = weekdayOf(d);
  return w === 0 || w === 6;
}

export function isWorkingDay(d: ISODate, holidays: Set<ISODate>): boolean {
  return !isWeekend(d) && !holidays.has(d);
}

export function nextWorkingDay(d: ISODate, holidays: Set<ISODate>): ISODate {
  let x = d;
  while (!isWorkingDay(x, holidays)) x = addDays(x, 1);
  return x;
}

/** End date after taking `days` working days starting at `start` (start counts as day 1). */
export function endAfterWorkingDays(start: ISODate, days: number, holidays: Set<ISODate>): ISODate {
  let x = nextWorkingDay(start, holidays);
  let counted = 1;
  while (counted < days) {
    x = addDays(x, 1);
    if (isWorkingDay(x, holidays)) counted++;
  }
  return x;
}

export function countWorkingDays(start: ISODate, end: ISODate, holidays: Set<ISODate>): number {
  let n = 0;
  for (let x = start; x <= end; x = addDays(x, 1)) if (isWorkingDay(x, holidays)) n++;
  return n;
}

/** Monday of the week containing d (weeks run Monday–Sunday). */
export function mondayOf(d: ISODate): ISODate {
  const w = weekdayOf(d);
  return addDays(d, w === 0 ? -6 : 1 - w);
}

/** "Friday 11 December 2026" — always shown to the user before anything is saved. */
export function formatLong(d: ISODate): string {
  return new Intl.DateTimeFormat("en-GB", {
    weekday: "long", day: "numeric", month: "long", year: "numeric", timeZone: "UTC",
  }).format(toUTC(d)).replace(",", "");
}
