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
  code: 'no_project' | 'ambiguous_project' | 'needs_times' | 'leave' | 'entry_overlap' | 'suggestion_overlap' | 'not_work_day' | 'outside_hours' | 'break' | 'unconfirmed' | 'changed' | 'cancelled'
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
    /** null for a Jira ACTIVITY suggestion: Jira does not record how long the work took, so no time is ever invented. */
    start_time: string | null; end_time: string | null
    suggested_project_id: string | null
    candidate_project_ids: string[]
    self_response: string | null
    event_title: string
    source_change?: { kind?: string; title?: string; start?: string; end?: string } | null
    status?: string
    /** 'jira' changes the wording of source-change warnings; anything else is treated as a calendar. */
    provider?: string
  },
  ctx: DayContext | null,
  entries: Slot[],
  otherPending: { id: string; start_time: string | null; end_time: string | null; event_title: string; provider?: string }[],
  /** The values to check; when the person edits the card these replace the suggested ones. */
  chosen?: { project_id?: string | null; start_time?: string; end_time?: string },
): Warning[] {
  const w: Warning[] = []
  const startT = chosen?.start_time ?? s.start_time
  const endT = chosen?.end_time ?? s.end_time
  const slot: Slot | null = startT && endT ? { start_time: startT, end_time: endT } : null
  const project = chosen && 'project_id' in chosen ? chosen.project_id : s.suggested_project_id
  if (!project) {
    w.push(s.candidate_project_ids.length > 1
      ? { code: 'ambiguous_project', level: 'block', text: 'More than one project matches the title. Choose the correct project.' }
      : { code: 'no_project', level: 'block', text: 'No project was found in the title. Choose the project.' })
  }
  if (!slot) {
    w.push({ code: 'needs_times', level: 'warn', text: 'Jira does not record how long this took. Choose Edit and enter the start and end time yourself; no hours are assumed.' })
  }
  // Check existing entries as well as pending suggestions, including those from another provider.
  const clash = slot ? entries.find((e) => overlaps(slot, e)) : undefined
  if (clash) w.push({ code: 'entry_overlap', level: 'block', text: `Overlaps a timesheet entry you already have (${clash.start_time.slice(0, 5)}–${clash.end_time.slice(0, 5)}).` })
  const sClash = slot ? otherPending.find((o): o is typeof o & { start_time: string; end_time: string } => o.id !== s.id && !!o.start_time && !!o.end_time && overlaps(slot, { start_time: o.start_time, end_time: o.end_time })) : undefined
  if (sClash) w.push({ code: 'suggestion_overlap', level: 'block', text: `Overlaps another suggestion (${sClash.provider === 'jira' ? 'Jira' : 'Google Calendar'}: ${sClash.event_title || 'untitled'}, ${sClash.start_time.slice(0, 5)}–${sClash.end_time.slice(0, 5)}). The same hours are never counted twice: dismiss one of them or change the times.` })
  if (ctx && slot) {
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
  const jira = s.provider === 'jira'
  if (ch?.kind === 'cancelled') w.push({ code: 'cancelled', level: 'warn', text: jira ? 'This worklog or activity is no longer in Jira (deleted or moved). Your timesheet entry was not changed.' : 'This meeting is no longer in your calendar (cancelled, declined or moved). Your timesheet entry was not changed.' })
  else if (ch?.kind === 'changed') w.push({ code: 'changed', level: 'warn', text: `The ${jira ? 'Jira worklog' : 'calendar meeting'} changed after you decided${ch.start && ch.end ? ` (now ${ch.start}–${ch.end})` : ''}. Your timesheet entry was not changed.` })
  return w
}
