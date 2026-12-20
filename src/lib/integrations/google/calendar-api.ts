// Google Calendar API (events.list on the PRIMARY calendar) and conversion of its events into
// provider-neutral ActivityCandidate values (update 0019). Read-only: no write call exists here.
//
// Data minimisation: the request asks Google for only the fields below. Attendee e-mail
// addresses, descriptions, locations, meeting links and attachments are never requested, so
// they can never be stored or logged.
import type { ActivityCandidate, FetchResult, SkipCounts, SkipReason } from '../types'
import { APP_MARKER_KEY, APP_MARKER_VALUE } from './leave-events'
import { zoned } from '@/lib/suggestions/time'
import { GoogleError } from './errors'
import type { Fetch } from './oauth'

const EVENTS_URL = 'https://www.googleapis.com/calendar/v3/calendars/primary/events'
const FIELDS = 'nextPageToken,items(id,status,summary,start,end,eventType,transparency,visibility,attendees(self,responseStatus,additionalGuests),attendeesOmitted,updated,extendedProperties/private)'
export const MAX_PAGES = 8
const PAGE_SIZE = 250

export interface RawEvent {
  id?: string
  status?: string
  summary?: string
  start?: { date?: string; dateTime?: string }
  end?: { date?: string; dateTime?: string }
  eventType?: string
  transparency?: string
  visibility?: string
  attendees?: { self?: boolean; responseStatus?: string; additionalGuests?: number }[]
  attendeesOmitted?: boolean
  updated?: string
  extendedProperties?: { private?: Record<string, string> }
}

/**
 * Every event of the primary calendar overlapping [from, to), recurring meetings expanded into
 * their individual instances (singleEvents), cancelled ones included so changes can be seen.
 * Follows nextPageToken up to MAX_PAGES; if there are still more pages it refuses (a partial
 * day must never be treated as complete, because missing events would be withdrawn).
 */
export async function listPrimaryEvents(accessToken: string, from: Date, to: Date, timeZone: string, f: Fetch = fetch): Promise<RawEvent[]> {
  const out: RawEvent[] = []
  let pageToken: string | undefined
  for (let page = 0; page < MAX_PAGES; page++) {
    const q = new URLSearchParams({
      timeMin: from.toISOString(), timeMax: to.toISOString(), timeZone,
      singleEvents: 'true', orderBy: 'startTime', showDeleted: 'true', maxResults: String(PAGE_SIZE), fields: FIELDS,
    })
    if (pageToken) q.set('pageToken', pageToken)
    let res: Response
    try {
      res = await f(`${EVENTS_URL}?${q.toString()}`, { headers: { Authorization: `Bearer ${accessToken}`, Accept: 'application/json' }, cache: 'no-store' })
    } catch {
      throw new GoogleError('network', 'network')
    }
    if (!res.ok) throw await apiError(res)
    const j = (await res.json().catch(() => null)) as { items?: RawEvent[]; nextPageToken?: string } | null
    if (!j || typeof j !== 'object' || Array.isArray(j)
      || ('items' in j && !Array.isArray(j.items))
      || ('nextPageToken' in j && typeof j.nextPageToken !== 'string')
      || j.items?.some((e) => !e || typeof e !== 'object' || typeof e.id !== 'string' || !e.id))
      throw new GoogleError('api', 'bad events response')
    out.push(...(j.items ?? []))
    pageToken = j.nextPageToken
    if (!pageToken) return out
  }
  throw new GoogleError('api', 'too many events for one day')
}

async function apiError(res: Response): Promise<GoogleError> {
  const j = (await res.json().catch(() => ({}))) as { error?: { status?: string; errors?: { reason?: string }[] } }
  const reason = j.error?.errors?.[0]?.reason ?? ''
  if (res.status === 401) return new GoogleError('unauthorized', 'unauthorized')
  if (res.status === 429 || /rateLimit|quotaExceeded|userRateLimit/i.test(reason)) return new GoogleError('rate_limited', 'rate limited')
  if (res.status === 403) {
    if (/accessNotConfigured|SERVICE_DISABLED/i.test(reason) || j.error?.status === 'PERMISSION_DENIED' && /accessNotConfigured/i.test(reason)) return new GoogleError('api_disabled', 'api disabled')
    if (/insufficientPermissions|forbidden|ACCESS_TOKEN_SCOPE_INSUFFICIENT/i.test(reason + (j.error?.status ?? ''))) return new GoogleError('missing_permission', 'insufficient permissions')
    return new GoogleError('missing_permission', 'forbidden')
  }
  return new GoogleError('api', `http ${res.status}`)
}

export interface NormaliseOptions {
  /** The company time zone: dates and clock times are taken in it. */
  timeZone: string
  /** The working date being asked for (company time zone). */
  date: string
  /** Meetings that have not ended by now are not suggested. */
  now: Date
  /** Explicit per-import employee choice; never treats Free, declined, unfinished or leave events as work. */
  includeBusyWithoutGuests?: boolean
}

const bump = (c: SkipCounts, k: SkipReason) => { c[k] = (c[k] ?? 0) + 1 }

/**
 * Turn Google's events into candidates for ONE company-time-zone day.
 *   skipped: cancelled, declined by the person, all-day, not a meeting (out of office, focus time,
 *   working location, birthdays, ...), Free, no visible guests (unless explicitly requested), still
 *   in the future or running, crossing midnight, or zero length.
 * Times are cut to the minute (start rounded down, end rounded down). Nothing is invented.
 */
export function normaliseEvents(events: RawEvent[], o: NormaliseOptions): FetchResult {
  const skipped: SkipCounts = {}
  const candidates: ActivityCandidate[] = []
  const cancelledIds: string[] = []
  const seen = new Set<string>()
  for (const e of events) {
    if (!e.id) continue
    if (e.status === 'cancelled') { cancelledIds.push(e.id); bump(skipped, 'cancelled'); continue }
    if (seen.has(e.id)) continue
    seen.add(e.id)
    // Approved leave this application put in the calendar is an ABSENCE, never worked time. It is
    // recognised by the private marker it carries, not by its title, which the person may rename.
    if (e.extendedProperties?.private?.[APP_MARKER_KEY] === APP_MARKER_VALUE) { bump(skipped, 'app_generated'); continue }
    // Explicit privacy marking is an opt-out even when the meeting has other guests.
    if (e.visibility === 'private' || e.visibility === 'confidential') { bump(skipped, 'private_event'); continue }
    const self = e.attendees?.find((a) => a.self)
    if (self?.responseStatus === 'declined') { bump(skipped, 'declined'); continue }
    if (!e.start?.dateTime || !e.end?.dateTime) {
      if (e.start?.date) bump(skipped, 'all_day')
      continue
    }
    const start = new Date(e.start.dateTime)
    const end = new Date(e.end.dateTime)
    if (Number.isNaN(start.getTime()) || Number.isNaN(end.getTime())) continue
    const a = zoned(start, o.timeZone)
    if (a.date !== o.date) continue // belongs to another day (it only overlapped this one)
    if (e.eventType && e.eventType !== 'default') { bump(skipped, 'not_a_meeting'); continue }
    // Busy/Free and visible attendee metadata do not establish whether an event was
    // personal. Keep the reasons separate rather than labelling both "personal".
    if (e.transparency === 'transparent') { bump(skipped, 'free'); continue }
    const others = (e.attendees ?? []).some((x) => !x.self || (x.additionalGuests ?? 0) > 0)
    const uncertain = !others
    if (uncertain && e.attendeesOmitted !== true && !o.includeBusyWithoutGuests) { bump(skipped, 'no_visible_guests'); continue }
    if (end.getTime() > o.now.getTime()) { bump(skipped, 'not_finished'); continue }
    const b = zoned(end, o.timeZone)
    if (b.date !== a.date) { bump(skipped, 'crosses_midnight'); continue }
    if (b.h * 60 + b.m <= a.h * 60 + a.m) { bump(skipped, 'no_duration'); continue }
    const r = self?.responseStatus
    candidates.push({
      externalId: e.id,
      sourceId: 'primary',
      title: (e.summary ?? '').trim() || '(No title)',
      start, end,
      selfResponse: r === 'accepted' || r === 'tentative' || r === 'needsAction' ? r : !self && !uncertain ? 'organizer' : null,
      updated: e.updated ? new Date(e.updated) : null,
      ...(uncertain ? { attendanceUnverified: true } : {}),
    })
  }
  return { candidates, skipped, cancelledIds }
}
