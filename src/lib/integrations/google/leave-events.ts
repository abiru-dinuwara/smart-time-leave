// Writing approved leave into the employee's OWN Google Calendar (update 0022).
//
// Only three calls exist here — insert, patch and delete on the person's primary calendar — and every
// event this application creates carries a private marker so it can always be recognised again
// (never by its title). Nothing about WHY the person is away is sent to Google: no leave type, no
// reason, no medical detail, and no attendees, so nobody is ever invited or notified.
import { GoogleError } from './errors'
import type { Fetch } from './oauth'

const EVENTS_URL = 'https://www.googleapis.com/calendar/v3/calendars/primary/events'

/** The private marker: the key Google stores for us, and what the suggestion importer looks for. */
export const APP_MARKER_KEY = 'stlApp'
export const APP_MARKER_VALUE = 'smart-time-leave'
export const APP_KIND_KEY = 'stlKind'
export const APP_KIND_LEAVE = 'approved-leave'

export const LEAVE_EVENT_TITLE = 'Out of Office'
export const LEAVE_EVENT_SOURCE = 'Smart Time & Leave'

export interface LeaveEventJob {
  id: string
  workDate: string          // yyyy-mm-dd in the company time zone
  allDay: boolean
  startMin: number | null   // minutes from midnight, company time zone
  endMin: number | null
  timeZone: string
  leaveRequestId: string
}

const pad = (n: number) => String(n).padStart(2, '0')
/** 09:30 from 570. Minutes are company-time-zone clock minutes, so no offset arithmetic is needed. */
export const clock = (min: number) => `${pad(Math.floor(min / 60) % 24)}:${pad(min % 60)}:00`
const nextDay = (d: string) => {
  const t = new Date(`${d}T00:00:00Z`)
  t.setUTCDate(t.getUTCDate() + 1)
  return t.toISOString().slice(0, 10)
}

export interface EventBody {
  summary: string
  description: string
  status: 'confirmed'
  transparency: 'opaque'
  visibility: 'private'
  start: { date?: string; dateTime?: string; timeZone?: string }
  end: { date?: string; dateTime?: string; timeZone?: string }
  reminders: { useDefault: false; overrides: [] }
  source?: { title: string; url: string }
  extendedProperties: { private: Record<string, string> }
  id?: string
}

/**
 * What the calendar should show for one approved leave day.
 *  * a whole working day -> an ALL-DAY event (Google wants a date and the day after it as the end);
 *  * a half-day session  -> the exact scheduled hours of that session, in the company time zone.
 * The event is busy (opaque) and private, so colleagues see only that the person is unavailable.
 */
export function buildLeaveEvent(job: LeaveEventJob, appUrl?: string): EventBody {
  const base: EventBody = {
    summary: LEAVE_EVENT_TITLE,
    description: 'Approved leave. Added automatically by Smart Time & Leave; it is removed again if the leave is cancelled.',
    status: 'confirmed',
    transparency: 'opaque',   // the time is shown as busy
    visibility: 'private',
    start: {}, end: {},
    reminders: { useDefault: false, overrides: [] },  // a day off needs no alarm
    ...(appUrl && /^https?:\/\//i.test(appUrl) ? { source: { title: LEAVE_EVENT_SOURCE, url: appUrl } } : {}),
    extendedProperties: {
      private: {
        [APP_MARKER_KEY]: APP_MARKER_VALUE,
        [APP_KIND_KEY]: APP_KIND_LEAVE,
        stlLeaveId: job.leaveRequestId,
        stlDate: job.workDate,
      },
    },
  }
  if (job.allDay) {
    base.start = { date: job.workDate }
    base.end = { date: nextDay(job.workDate) }   // Google treats the end date as exclusive
  } else {
    if (job.startMin === null || job.endMin === null) throw new Error('a half-day leave event needs both times')
    base.start = { dateTime: `${job.workDate}T${clock(job.startMin)}`, timeZone: job.timeZone }
    base.end = { dateTime: `${job.endMin === 1440 ? nextDay(job.workDate) : job.workDate}T${clock(job.endMin)}`, timeZone: job.timeZone }
  }
  return base
}

/**
 * A stable event id derived from the job row, so that a request that timed out and is tried again
 * cannot create a second event. Google requires base32hex (0-9, a-v) and at least 5 characters.
 */
export function eventIdFor(jobId: string): string {
  const hex = jobId.replace(/-/g, '').toLowerCase()
  let out = ''
  for (const c of hex) out += '0123456789abcdefghijklmnopqrstuv'[parseInt(c, 16)]
  return `stl${out}`
}

export type WriteOutcome = { ok: true; eventId: string | null }

async function call(url: string, init: RequestInit, f: Fetch): Promise<Response> {
  try {
    return await f(url, { ...init, cache: 'no-store' })
  } catch {
    throw new GoogleError('network', 'network')
  }
}

const headers = (token: string) => ({ Authorization: `Bearer ${token}`, 'Content-Type': 'application/json', Accept: 'application/json' })

export async function writeError(res: Response): Promise<GoogleError> {
  const j = (await res.json().catch(() => ({}))) as { error?: { status?: string; message?: string; errors?: { reason?: string }[] } }
  const reason = `${j.error?.errors?.[0]?.reason ?? ''} ${j.error?.status ?? ''}`
  if (res.status === 401) return new GoogleError('unauthorized', 'unauthorized')
  if (res.status === 429 || /rateLimit|quotaExceeded|userRateLimit|backendError/i.test(reason)) return new GoogleError('rate_limited', 'rate limited')
  if (res.status === 403) {
    if (/accessNotConfigured|SERVICE_DISABLED/i.test(reason)) return new GoogleError('api_disabled', 'api disabled')
    return new GoogleError('missing_permission', 'forbidden')
  }
  if (res.status >= 500) return new GoogleError('api', `http ${res.status}`)
  return new GoogleError('api', `http ${res.status}`)
}

/** Create the event. A 409 means a previous attempt already created it: the same id is simply updated. */
export async function insertLeaveEvent(token: string, job: LeaveEventJob, f: Fetch = fetch, appUrl?: string): Promise<WriteOutcome> {
  const id = eventIdFor(job.id)
  const body = { ...buildLeaveEvent(job, appUrl), id }
  const res = await call(`${EVENTS_URL}?sendUpdates=none`, { method: 'POST', headers: headers(token), body: JSON.stringify(body) }, f)
  // A conflicting stable event id can mean an earlier insert succeeded; update it instead of making a duplicate.
  if (res.status === 409) return await patchLeaveEvent(token, id, job, f, appUrl)
  if (!res.ok) throw await writeError(res)
  const j = (await res.json().catch(() => ({}))) as { id?: string }
  return { ok: true, eventId: j.id ?? id }
}

/** Update an event this application created. If it is gone (the person deleted it) it is created again. */
export async function patchLeaveEvent(token: string, eventId: string, job: LeaveEventJob, f: Fetch = fetch, appUrl?: string): Promise<WriteOutcome> {
  const res = await call(`${encodeURI(`${EVENTS_URL}/${eventId}`)}?sendUpdates=none`,
    { method: 'PATCH', headers: headers(token), body: JSON.stringify(buildLeaveEvent(job, appUrl)) }, f)
  if (res.status === 404 || res.status === 410) {
    const fresh = { ...buildLeaveEvent(job, appUrl) }   // no fixed id: the old one cannot be reused
    const again = await call(`${EVENTS_URL}?sendUpdates=none`, { method: 'POST', headers: headers(token), body: JSON.stringify(fresh) }, f)
    if (!again.ok) throw await writeError(again)
    const k = (await again.json().catch(() => ({}))) as { id?: string }
    return { ok: true, eventId: k.id ?? null }
  }
  if (!res.ok) throw await writeError(res)
  const j = (await res.json().catch(() => ({}))) as { id?: string }
  return { ok: true, eventId: j.id ?? eventId }
}

/** Remove the event. Already gone (404 / 410) counts as done, so a repeated deletion is harmless. */
export async function deleteLeaveEvent(token: string, eventId: string, f: Fetch = fetch): Promise<WriteOutcome> {
  const res = await call(`${encodeURI(`${EVENTS_URL}/${eventId}`)}?sendUpdates=none`, { method: 'DELETE', headers: headers(token) }, f)
  // Cancellation is complete if the event is already gone, including after a previous retry.
  if (res.ok || res.status === 404 || res.status === 410) return { ok: true, eventId: null }
  throw await writeError(res)
}
