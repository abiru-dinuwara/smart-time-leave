// The leave assistant end to end, with its data sources passed in so every failure path can be tested.
//
//   check the text and the answers  →  load the employee's calendar  →  read the request
//   →  (when exact dates were found) ask the database's own leave preview for the per-year balance
//   →  show it.
//
// Nothing is saved, approved or submitted here. If the schedule, the project dates or the balance
// cannot be loaded or do not look right, the answer is an error that says so: there is no
// Monday–Friday fallback, no assumed balance and no substituted project date.

import { WorkCalendar, readCalendarData } from './calendar'
import { AssistUnavailableError } from './errors'
import { isEventId, type DatedEvent, type ProjectRef } from './events'
import { isValidISO, type ISODate } from './dates'
import { LEAVE_TYPES, parseLeaveRequest, MAX_DURATION_DAYS, type Answers, type LeaveDraft, type ParseResult, type QuestionId } from './parse'
import { applyBalance, readPreview } from './balance'

export const MAX_TEXT = 300

export type AssistResponse = (ParseResult | { kind: 'error'; message: string }) & {
  /** fingerprint of the request text this answer belongs to; answers to its questions must carry it back */
  key: string
}

export interface AssistDeps {
  /** the database's leave_assist_calendar() answer, unchecked */
  loadCalendar(): Promise<unknown>
  /** the employee's own active projects and their dated events (deadlines, milestones) */
  loadProjects(today: ISODate): Promise<{ projects: ProjectRef[]; events: DatedEvent[] }>
  /** the database's leave_request_preview() answer for this request, unchecked */
  loadPreview(draft: LeaveDraft): Promise<unknown>
}

/**
 * A short fingerprint of the request text (ignoring case and extra spaces). A clarification answer is only
 * accepted together with the fingerprint of the text it was asked about, so an answer given for earlier
 * wording can never be applied to text that has since been edited.
 */
export function requestKey(text: string): string {
  const norm = text.trim().replace(/\s+/g, ' ').toLowerCase()
  let h = 0x811c9dc5
  for (let i = 0; i < norm.length; i++) {
    h ^= norm.charCodeAt(i)
    h = Math.imul(h, 0x01000193) >>> 0
  }
  return `${h.toString(16).padStart(8, '0')}.${norm.length}`
}

const ANSWER_VALIDATORS: Record<QuestionId, (v: string) => boolean> = {
  startDate: isValidISO,
  endDate: isValidISO,
  leaveType: (v) => (LEAVE_TYPES as string[]).includes(v),
  half: (v) => v === 'none' || v === 'AM' || v === 'PM',
  duration: (v) => /^\d{1,3}$/.test(v) && Number(v) >= 1 && Number(v) <= MAX_DURATION_DAYS,
  event: isEventId,
}

/** Only known answer keys with well-formed values are accepted; anything else is refused, not ignored. */
export function sanitizeAnswers(raw: unknown): { answers: Answers } | { error: string } {
  if (raw === undefined || raw === null) return { answers: {} }
  if (typeof raw !== 'object' || Array.isArray(raw)) return { error: 'That answer was not understood. Check the dates again.' }
  const answers: Answers = {}
  for (const [k, v] of Object.entries(raw as Record<string, unknown>)) {
    if (!Object.hasOwn(ANSWER_VALIDATORS, k)) return { error: 'That answer was not understood. Check the dates again.' }
    if (typeof v !== 'string' || v.length > 60 || !ANSWER_VALIDATORS[k as QuestionId](v)) {
      return { error: 'One of the answers was not valid. Check the dates again.' }
    }
    answers[k as QuestionId] = v
  }
  return { answers }
}

const FORM_NOTE = 'You can still fill in the leave form below.'

export async function runAssist(
  input: { text: unknown; answers?: unknown; answersKey?: unknown },
  deps: AssistDeps,
): Promise<AssistResponse> {
  const text = typeof input.text === 'string' ? input.text.trim() : ''
  const key = requestKey(text)
  const fail = (message: string): AssistResponse => ({ kind: 'error', message, key })

  if (!text) return fail('Describe the leave you need, for example "annual leave next Friday".')
  if (text.length > MAX_TEXT) return fail(`Please keep the description under ${MAX_TEXT} characters.`)

  const checked = sanitizeAnswers(input.answers)
  if ('error' in checked) return fail(checked.error)
  const answers = checked.answers
  // Do not reuse an answer from a previous version of the employee’s leave request.
  if (Object.keys(answers).length > 0 && input.answersKey !== key) {
    return fail('Your description changed after that question was asked, so the earlier answers were not used. Check the dates again.')
  }

  try {
    let raw: unknown
    try {
      raw = await deps.loadCalendar()
    } catch (e) {
      if (e instanceof AssistUnavailableError) throw e
      throw new AssistUnavailableError(`Your working schedule could not be loaded, so I can't work out dates reliably. ${FORM_NOTE}`, 'calendar')
    }
    const calendar = new WorkCalendar(readCalendarData(raw))

    // Project dates are needed only when the request refers to one; a failure is reported then, not before.
    let projects: ProjectRef[] = []
    let events: DatedEvent[] | null = null
    try {
      const loaded = await deps.loadProjects(calendar.from)
      projects = loaded.projects
      events = loaded.events
    } catch {
      events = null
    }

    const result = parseLeaveRequest(text, { today: calendar.from, calendar, events, projects }, answers)
    if (result.kind !== 'confirm') return { ...result, key }

    // Exact dates: only now is the balance asked for, and no confirmation is shown without it.
    if (result.draft.end_date < result.draft.start_date) {
      return fail('Those dates could not be put in order, so nothing was prepared. Check the dates again.') // unreachable by construction; never shown as a confirmation
    }
    let rawPreview: unknown
    try {
      rawPreview = await deps.loadPreview(result.draft)
    } catch (e) {
      if (e instanceof AssistUnavailableError) throw e
      throw new AssistUnavailableError(`Your leave balance could not be checked right now, so I can't confirm these dates. ${FORM_NOTE}`, 'balance')
    }
    const preview = readPreview(rawPreview, result.draft, calendar)
    if ('refused' in preview) return { kind: 'reject', reason: preview.refused, suggestion: 'Use the leave form below to adjust the dates.', key }
    return { ...applyBalance(result, preview.data, calendar), key }
  } catch (e) {
    if (e instanceof AssistUnavailableError) return fail(e.message)
    return fail(`The assistant hit a problem and could not check that. ${FORM_NOTE}`)
  }
}
