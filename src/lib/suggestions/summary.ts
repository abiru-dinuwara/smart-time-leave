// Plain-language result of "Get Suggestions" (update 0019). Pure, so it is tested.
import type { SkipCounts, SkipReason } from '@/lib/integrations/types'
import type { JiraSkipCounts, JiraSkipReason } from '@/lib/integrations/jira/jira-api'

export interface SummaryInput {
  counts: { inserted: number; updated: number; withdrawn: number; recorded_changes: number; unchanged: number }
  skipped: SkipCounts
  found: number
}

const SKIP_TEXT: Record<SkipReason, string> = {
  cancelled: 'cancelled', declined: 'declined by you', all_day: 'all-day', not_a_meeting: 'out of office, focus time or similar',
  personal: 'excluded by the older personal-event filter',
  private_event: 'marked Private or Confidential (log work manually if appropriate)',
  free: 'marked Free in Google Calendar',
  no_visible_guests: 'with no other guest visible in the Google response',
  not_finished: 'not finished yet', crosses_midnight: 'running past midnight', no_duration: 'with no length',
  app_generated: 'your approved leave (added by this app)',
}

export function syncSummary(r: SummaryInput, isToday: boolean): string {
  const parts: string[] = []
  if (r.found === 0) parts.push(`No finished meetings found in your Google Calendar for ${isToday ? 'today' : 'this day'}.`)
  else {
    const fresh = r.counts.inserted
    parts.push(`${r.found} finished meeting${r.found === 1 ? '' : 's'} found: ${fresh} new suggestion${fresh === 1 ? '' : 's'}${r.counts.updated ? `, ${r.counts.updated} updated from your calendar` : ''}${r.counts.unchanged ? `, ${r.counts.unchanged} already listed` : ''}.`)
  }
  if (r.counts.withdrawn) parts.push(`${r.counts.withdrawn} suggestion${r.counts.withdrawn === 1 ? ' was' : 's were'} removed because the meeting is no longer eligible or available for this day.`)
  if (r.counts.recorded_changes) parts.push(`${r.counts.recorded_changes} meeting${r.counts.recorded_changes === 1 ? ' you already decided on has' : 's you already decided on have'} changed in your calendar; your timesheet was not touched.`)
  const skipped = (Object.keys(r.skipped) as SkipReason[]).filter((k) => r.skipped[k])
  if (skipped.length) parts.push(`Skipped: ${skipped.map((k) => `${r.skipped[k]} ${SKIP_TEXT[k]}`).join(', ')}.`)
  if (r.skipped.no_visible_guests) parts.push('If you know these were work events, tick "Include busy events without visible guests" and get suggestions again. Review each event before accepting.')
  return parts.join(' ')
}

// ------------------------------------------------------------------ Jira (update 0020)

const JIRA_SKIP_TEXT: Record<JiraSkipReason, string> = {
  no_duration: 'worklogs with no length', crosses_midnight: 'worklogs running past midnight', not_finished: 'worklogs that have not finished yet',
  invalid: 'worklogs that could not be read', covered_by_worklog: 'status changes on issues where you also logged work (the worklog already says how long it took)',
}

export interface JiraSummaryInput {
  counts: { inserted: number; updated: number; withdrawn: number; recorded_changes: number; unchanged: number }
  skipped: JiraSkipCounts
  worklogs: number
  activities: number
  activityNote: string | null
}

export function jiraSyncSummary(r: JiraSummaryInput, isToday: boolean): string {
  const parts: string[] = []
  const found = r.worklogs + r.activities
  if (found === 0) parts.push(`No Jira worklogs or status changes of yours found for ${isToday ? 'today' : 'this day'}.`)
  else {
    const bits = [r.worklogs ? `${r.worklogs} worklog${r.worklogs === 1 ? '' : 's'}` : '', r.activities ? `${r.activities} issue${r.activities === 1 ? '' : 's'} you moved (hours not recorded in Jira: you must enter them)` : ''].filter(Boolean)
    const fresh = r.counts.inserted
    parts.push(`Jira: ${bits.join(' and ')} found: ${fresh} new suggestion${fresh === 1 ? '' : 's'}${r.counts.updated ? `, ${r.counts.updated} updated from Jira` : ''}${r.counts.unchanged ? `, ${r.counts.unchanged} already listed` : ''}.`)
  }
  if (r.counts.withdrawn) parts.push(`${r.counts.withdrawn} Jira suggestion${r.counts.withdrawn === 1 ? ' was' : 's were'} removed because the item is no longer in Jira.`)
  if (r.counts.recorded_changes) parts.push(`${r.counts.recorded_changes} Jira item${r.counts.recorded_changes === 1 ? ' you already decided on has' : 's you already decided on have'} changed in Jira; your timesheet was not touched.`)
  const skipped = (Object.keys(r.skipped) as JiraSkipReason[]).filter((k) => r.skipped[k])
  if (skipped.length) parts.push(`Skipped: ${skipped.map((k) => `${r.skipped[k]} ${JIRA_SKIP_TEXT[k]}`).join(', ')}.`)
  if (r.activityNote) parts.push(r.activityNote)
  return parts.join(' ')
}
