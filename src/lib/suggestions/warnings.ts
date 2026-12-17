// Review warnings shown on each suggestion card and re-checked when accepting (update 0019).
// Pure: the page passes in the person's own day context; the database enforces the hard rules again.
import { toMin } from '@/lib/dates'

export interface DayContext {
  work_day: boolean
  holiday: string | null
  day_start_min: number
  break_start_min: number
  break_end_min: number
  day_end_min: number
  leave_sessions: ('full' | 'AM' | 'PM')[]
}

export interface Slot { start_time: string; end_time: string }

export interface Warning {
  code: 'no_project' | 'ambiguous_project' | 'leave' | 'entry_overlap' | 'suggestion_overlap' | 'not_work_day' | 'outside_hours' | 'break' | 'unconfirmed' | 'changed' | 'cancelled'
  /** block = accepting is refused until fixed; warn = review, can still be accepted. */
  level: 'block' | 'warn'
  text: string
}

const hm = (m: number) => `${String(Math.floor(m / 60)).padStart(2, '0')}:${String(m % 60).padStart(2, '0')}`
const overlaps = (a: Slot, b: Slot) => toMin(a.start_time) < toMin(b.end_time) && toMin(a.end_time) > toMin(b.start_time)

/** Same rule as the database function _entry_hits_leave. */
export function hitsLeave(start: number, end: number, session: 'full' | 'AM' | 'PM', c: DayContext): boolean {
  if (session === 'AM') return start < c.break_start_min && end > c.day_start_min
  if (session === 'PM') return start < c.day_end_min && end > c.break_end_min
  return true
}

export function suggestionWarnings(
  s: {
    id: string
    start_time: string; end_time: string
    suggested_project_id: string | null
    candidate_project_ids: string[]
    self_response: string | null
    event_title: string
    source_change?: { kind?: string; title?: string; start?: string; end?: string } | null
    status?: string
  },
  ctx: DayContext | null,
  entries: Slot[],
  otherPending: { id: string; start_time: string; end_time: string; event_title: string }[],
  /** The values to check; when the person edits the card these replace the suggested ones. */
  chosen?: { project_id?: string | null; start_time?: string; end_time?: string },
): Warning[] {
  const w: Warning[] = []
  const slot: Slot = { start_time: chosen?.start_time ?? s.start_time, end_time: chosen?.end_time ?? s.end_time }
  const project = chosen && 'project_id' in chosen ? chosen.project_id : s.suggested_project_id
  if (!project) {
    w.push(s.candidate_project_ids.length > 1
      ? { code: 'ambiguous_project', level: 'block', text: 'More than one project matches the title. Choose the correct project.' }
      : { code: 'no_project', level: 'block', text: 'No project was found in the title. Choose the project.' })
  }
  const clash = entries.find((e) => overlaps(slot, e))
  if (clash) w.push({ code: 'entry_overlap', level: 'block', text: `Overlaps a timesheet entry you already have (${clash.start_time.slice(0, 5)}–${clash.end_time.slice(0, 5)}).` })
  const sClash = otherPending.find((o) => o.id !== s.id && overlaps(slot, o))
  if (sClash) w.push({ code: 'suggestion_overlap', level: 'block', text: `Overlaps another suggested meeting (${sClash.event_title || 'meeting'}, ${sClash.start_time.slice(0, 5)}–${sClash.end_time.slice(0, 5)}). Dismiss one of them or change the times.` })
  if (ctx) {
    const a = toMin(slot.start_time), b = toMin(slot.end_time)
    const hit = ctx.leave_sessions.find((l) => hitsLeave(a, b, l, ctx))
    if (hit) w.push({ code: 'leave', level: 'block', text: `Overlaps your approved ${hit === 'AM' ? 'morning' : hit === 'PM' ? 'afternoon' : 'full-day'} leave. It cannot be added; log only the hours outside your leave.` })
    if (!ctx.work_day) w.push({ code: 'not_work_day', level: 'warn', text: ctx.holiday ? `Public holiday (${ctx.holiday}): not a scheduled working day.` : 'Not a scheduled working day for you.' })
    else if (a < ctx.day_start_min || b > ctx.day_end_min) w.push({ code: 'outside_hours', level: 'warn', text: `Outside your scheduled hours (${hm(ctx.day_start_min)}–${hm(ctx.day_end_min)}). Check it is real work time.` })
    else if (a < ctx.break_end_min && b > ctx.break_start_min) w.push({ code: 'break', level: 'warn', text: `Overlaps your scheduled break (${hm(ctx.break_start_min)}–${hm(ctx.break_end_min)}). Add a break if you took one.` })
  }
  if (s.self_response === 'tentative' || s.self_response === 'needsAction')
    w.push({ code: 'unconfirmed', level: 'warn', text: 'You have not accepted this meeting in your calendar. Check you attended.' })
  const ch = s.source_change
  if (ch?.kind === 'cancelled') w.push({ code: 'cancelled', level: 'warn', text: 'This meeting is no longer in your calendar (cancelled, declined or moved). Your timesheet entry was not changed.' })
  else if (ch?.kind === 'changed') w.push({ code: 'changed', level: 'warn', text: `The calendar meeting changed after you decided${ch.start && ch.end ? ` (now ${ch.start}–${ch.end})` : ''}. Your timesheet entry was not changed.` })
  return w
}
