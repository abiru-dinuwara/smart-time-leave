// Plain-language result of "Get Suggestions" (update 0019). Pure, so it is tested.
import type { SkipCounts, SkipReason } from '@/lib/integrations/types'

export interface SummaryInput {
  counts: { inserted: number; updated: number; withdrawn: number; recorded_changes: number; unchanged: number }
  skipped: SkipCounts
  found: number
}

const SKIP_TEXT: Record<SkipReason, string> = {
  cancelled: 'cancelled', declined: 'declined by you', all_day: 'all-day', not_a_meeting: 'out of office, focus time or similar',
  personal: 'personal (nobody else invited, or shown as free)', not_finished: 'not finished yet', crosses_midnight: 'running past midnight', no_duration: 'with no length',
}

export function syncSummary(r: SummaryInput, isToday: boolean): string {
  const parts: string[] = []
  if (r.found === 0) parts.push(`No finished meetings found in your Google Calendar for ${isToday ? 'today' : 'this day'}.`)
  else {
    const fresh = r.counts.inserted
    parts.push(`${r.found} finished meeting${r.found === 1 ? '' : 's'} found: ${fresh} new suggestion${fresh === 1 ? '' : 's'}${r.counts.updated ? `, ${r.counts.updated} updated from your calendar` : ''}${r.counts.unchanged ? `, ${r.counts.unchanged} already listed` : ''}.`)
  }
  if (r.counts.withdrawn) parts.push(`${r.counts.withdrawn} suggestion${r.counts.withdrawn === 1 ? ' was' : 's were'} removed because the meeting is no longer in your calendar.`)
  if (r.counts.recorded_changes) parts.push(`${r.counts.recorded_changes} meeting${r.counts.recorded_changes === 1 ? ' you already decided on has' : 's you already decided on have'} changed in your calendar; your timesheet was not touched.`)
  const skipped = (Object.keys(r.skipped) as SkipReason[]).filter((k) => r.skipped[k] && k !== 'cancelled')
  if (skipped.length) parts.push(`Skipped: ${skipped.map((k) => `${r.skipped[k]} ${SKIP_TEXT[k]}`).join(', ')}.`)
  return parts.join(' ')
}
