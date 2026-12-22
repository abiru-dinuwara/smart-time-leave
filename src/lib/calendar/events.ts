// Builds "add to calendar" links and .ics files for all-day events (leave, holidays).
// Pure functions: no network, no database.

import { addDays } from '@/lib/shared/dates'

export interface AllDayEvent {
  uid: string
  title: string
  /** first day, YYYY-MM-DD */
  start: string
  /** LAST day (inclusive), YYYY-MM-DD */
  end: string
  note?: string
  tentative?: boolean
}

const compact = (d: string) => d.replace(/-/g, '')
const enc = encodeURIComponent

/** Opens Google Calendar with the event filled in. */
export function googleCalendarLink(e: AllDayEvent): string {
  const q = new URLSearchParams({ action: 'TEMPLATE', text: e.title, dates: `${compact(e.start)}/${compact(addDays(e.end, 1))}` })
  if (e.note) q.set('details', e.note)
  return `https://calendar.google.com/calendar/render?${q.toString()}`
}

/** Opens Outlook (outlook.com / Microsoft 365) with the event filled in. */
export function outlookCalendarLink(e: AllDayEvent): string {
  return `https://outlook.live.com/calendar/0/deeplink/compose?path=${enc('/calendar/action/compose')}&rru=addevent&allday=true&subject=${enc(e.title)}&startdt=${e.start}&enddt=${addDays(e.end, 1)}${e.note ? `&body=${enc(e.note)}` : ''}`
}

// ---- iCalendar text ----
const esc = (s: string) => s.replace(/\\/g, '\\\\').replace(/;/g, '\;').replace(/,/g, '\\,').replace(/\r?\n/g, '\\n')

/** Lines longer than 75 bytes are folded, as the standard requires. */
function fold(line: string): string {
  const out: string[] = []
  let cur = ''
  let bytes = 0
  for (const ch of line) {
    const b = Buffer.byteLength(ch)
    if (bytes + b > (out.length ? 74 : 75)) { out.push(cur); cur = ''; bytes = 0 }
    cur += ch
    bytes += b
  }
  out.push(cur)
  return out.join('\r\n ')
}

const stamp = (now: Date) => now.toISOString().replace(/[-:]/g, '').replace(/\.\d{3}/, '')

/** A complete calendar file with the given all-day events. */
export function icsFile(name: string, events: AllDayEvent[], now = new Date()): string {
  const lines = ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//Smart Time and Leave//EN', 'CALSCALE:GREGORIAN', 'METHOD:PUBLISH', `X-WR-CALNAME:${esc(name)}`]
  for (const e of events) {
    lines.push(
      'BEGIN:VEVENT',
      `UID:${e.uid}@smart-time-leave`,
      `DTSTAMP:${stamp(now)}`,
      `DTSTART;VALUE=DATE:${compact(e.start)}`,
      `DTEND;VALUE=DATE:${compact(addDays(e.end, 1))}`,
      `SUMMARY:${esc(e.title)}`,
      ...(e.note ? [`DESCRIPTION:${esc(e.note)}`] : []),
      'TRANSP:OPAQUE',
      `STATUS:${e.tentative ? 'TENTATIVE' : 'CONFIRMED'}`,
      'END:VEVENT',
    )
  }
  lines.push('END:VCALENDAR')
  return lines.map(fold).join('\r\n') + '\r\n'
}

/** The title shown in a calendar for one leave request. */
export function leaveEventTitle(label: string, half: 'none' | 'AM' | 'PM' | null | undefined, pending = false): string {
  const part = half === 'AM' ? ' (morning)' : half === 'PM' ? ' (afternoon)' : ''
  return `Out of office: ${label}${part}${pending ? ' (awaiting approval)' : ''}`
}
