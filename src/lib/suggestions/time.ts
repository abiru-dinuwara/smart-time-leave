// Company-time-zone helpers for suggestions (update 0019). No dependencies; DST-safe.
import { addDays } from '@/lib/shared/dates'

const fmtCache = new Map<string, Intl.DateTimeFormat>()
function formatter(tz: string) {
  let f = fmtCache.get(tz)
  if (!f) {
    f = new Intl.DateTimeFormat('en-CA', { timeZone: tz, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit' })
    fmtCache.set(tz, f)
  }
  return f
}

export interface Zoned { date: string; time: string; h: number; m: number }

/** Wall-clock date and time of an instant in a time zone. */
export function zoned(d: Date, tz: string): Zoned {
  const p: Record<string, string> = {}
  for (const x of formatter(tz).formatToParts(d)) p[x.type] = x.value
  const h = Number(p.hour) % 24
  return { date: `${p.year}-${p.month}-${p.day}`, time: `${String(h).padStart(2, '0')}:${p.minute}`, h, m: Number(p.minute) }
}

/** Offset of a time zone from UTC at an instant, in milliseconds. */
function offsetMs(ms: number, tz: string): number {
  const p: Record<string, string> = {}
  for (const x of formatter(tz).formatToParts(new Date(ms))) p[x.type] = x.value
  const asUtc = Date.UTC(Number(p.year), Number(p.month) - 1, Number(p.day), Number(p.hour) % 24, Number(p.minute), Number(p.second))
  return asUtc - Math.floor(ms / 1000) * 1000
}

/** The instant at which a calendar day starts in a time zone. */
export function startOfDay(date: string, tz: string): Date {
  const [y, m, d] = date.split('-').map(Number)
  const naive = Date.UTC(y, m - 1, d)
  let t = naive - offsetMs(naive, tz)
  t = naive - offsetMs(t, tz)
  return new Date(t)
}

/** [start of the day, start of the next day) in the company time zone. */
export function dayWindow(date: string, tz: string): { from: Date; to: Date } {
  return { from: startOfDay(date, tz), to: startOfDay(addDays(date, 1), tz) }
}

export const minutesBetween = (a: string, b: string) => {
  const m = (t: string) => Number(t.slice(0, 2)) * 60 + Number(t.slice(3, 5))
  return m(b) - m(a)
}
