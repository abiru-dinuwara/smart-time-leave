// Provider-neutral shapes for work-activity integrations (update 0019).
//
// Google Calendar is the first provider. A later provider (GitHub, Jira, ...) implements
// WorkActivityProvider and produces ActivityCandidate values; the suggestion engine and the
// timesheet screens only ever see ActivityCandidate, never a provider's own payload.

/** A finished piece of activity that could become a timesheet entry. */
export interface ActivityCandidate {
  /** Stable id of the source item (for a recurring meeting: the instance id). */
  externalId: string
  /** The calendar / repository / site the item came from (scopes the id). */
  sourceId: string
  title: string
  start: Date
  end: Date
  /** The person's own reply for meetings. */
  selfResponse: 'accepted' | 'tentative' | 'needsAction' | 'organizer' | null
  /** The provider's last-modified time, if known. */
  updated: Date | null
  /** Google did not expose another attendee; the employee must confirm this was work. */
  attendanceUnverified?: boolean
}

/** Why an item from the provider was not turned into a suggestion (counts are shown to the person). */
export type SkipReason = 'cancelled' | 'declined' | 'all_day' | 'not_a_meeting' | 'personal' | 'private_event' | 'free' | 'no_visible_guests' | 'not_finished' | 'crosses_midnight' | 'no_duration' | 'app_generated'
export type SkipCounts = Partial<Record<SkipReason, number>>

export interface FetchWindow { from: Date; to: Date }

export interface FetchResult {
  candidates: ActivityCandidate[]
  skipped: SkipCounts
  /** Source ids that the provider reported as cancelled / deleted inside the window. */
  cancelledIds: string[]
}

export interface WorkActivityProvider {
  readonly id: string
  readonly label: string
  fetchActivity(userId: string, window: FetchWindow): Promise<FetchResult>
}

export const PROVIDER_GOOGLE_CALENDAR = 'google_calendar'
export const CALENDAR_ATTENDANCE_REVIEW = 'Review required: Google did not expose another attendee. Confirm this was work you actually did before accepting.'
