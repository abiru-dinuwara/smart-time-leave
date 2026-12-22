// Leave assistant: turns a plain-language request ("annual leave next Friday",
// "2 days after the PAY release") into exact dates for the leave form.
//
// It returns one of three outcomes:
//   confirm → exact dates worked out. They are only copied into the leave form;
//             the employee still checks them, adds a reason and presses Submit.
//   clarify → something is missing, ambiguous or contradictory: ask, never guess.
//   reject  → the request can't be done: say why and suggest a valid alternative.
//
// It saves nothing. The normal saveLeave action and the database still run every
// check when the form is submitted.
//
// This file works out DATES only. Which days count as working days comes from the
// employee's own calendar (calendar.ts: their company or personal schedule for each
// date, plus holidays). The amount of leave and the balance of every calendar year
// come afterwards from the database's own leave preview (balance.ts) — the parser
// never decides a balance and never assumes a Monday–Friday week.
//
// Documented date rules (also shown in the help text):
//   "Friday" / "this Friday" / "coming Friday" = the soonest Friday from today (today included)
//   "next Friday" = the Friday in NEXT calendar week (weeks run Mon–Sun); if that differs
//                   from the coming Friday, the other date is offered as a one-tap alternative
//   A date without a year, when it is the first day = this year, or next year if that date
//                   has already passed
//   A last day without a year = the same year as the first day. Only a range that runs over New
//                   Year ("24 Dec to 2 Jan": the last day's month comes earlier and the range
//                   stays within about three months) moves the last day to the following year.
//                   Anything else that ends before it starts is asked about, never swapped,
//                   reinterpreted as another year or turned into a single day.
//   A year that is written ("24 December 2026") is always taken as written.
//   "11/12" style dates are ambiguous (11 Dec or 12 Nov?) → always asked
//   No length given = 1 working day, shown before the form is filled
//   "a week" = as many working days as your schedule has in a week
//   "after the PAY deadline" = that project's deadline; "after the PAY release" = a release
//                   milestone a project manager entered. One is never used for the other.

import {
  type ISODate, addDays, daysBetween, formatLong, isValidISO, makeISO, monthIndex, mondayOf, weekdayIndex, weekdayOf,
} from './dates'
import { CalendarRangeError, type WorkCalendar } from './calendar'
import { AssistUnavailableError } from './errors'
import {
  type DatedEvent, type EventKind, type ProjectRef, EVENT_KIND_LABEL, describeEvent, kindsForWord,
} from './events'
import type { LeaveType } from '../shared/types'

export type Half = 'none' | 'AM' | 'PM'
export type QuestionId = 'startDate' | 'endDate' | 'duration' | 'leaveType' | 'half' | 'event'
export type Answers = Partial<Record<QuestionId, string>>

export interface LeaveDraft {
  type: LeaveType
  start_date: ISODate
  end_date: ISODate
  half: Half
  days: number // working days (0.5 for a half day)
}

export interface Question {
  id: QuestionId
  text: string
  kind: 'choice' | 'date'
  options?: { label: string; value: string }[]
  /** date questions: earliest / latest day the picker offers (the database still checks) */
  min?: ISODate
  max?: ISODate
}

/** The project event a request counts from, shown in the confirmation so nothing is hidden. */
export interface EventInfo {
  id: string
  code: string
  projectName: string
  name: string
  kind: EventKind
  kindLabel: string
  date: ISODate
}

/** One calendar year of a request, from the database's leave preview. */
export interface YearBalance {
  year: number
  /** days this request takes from that year */
  requested: number
  /** the year's allowance; null = this leave type has no limit */
  allocated: number | null
  approved: number
  pending: number
  /** days left after this request; null when unlimited */
  remainingAfter: number | null
  unlimited: boolean
  enough: boolean
}

export type ParseResult =
  | { kind: 'confirm'; draft: LeaveDraft; summary: string; notes: string[]; alternatives: { label: string; answers: Answers }[]; event?: EventInfo; balance?: YearBalance[] }
  | { kind: 'clarify'; questions: Question[]; understood: string[] }
  | { kind: 'reject'; reason: string; suggestion?: string; balance?: YearBalance[] }

export interface ParseContext {
  /** today in the company time zone (the database's date) */
  today: ISODate
  /** the employee's own working days, per date */
  calendar: WorkCalendar
  /** deadlines and milestones of the employee's own active projects; null = could not be loaded */
  events: DatedEvent[] | null
  /** the employee's own active projects (so "the PAY release" is read as PAY even when PAY has no dates) */
  projects: ProjectRef[]
}

export const LEAVE_TYPES: LeaveType[] = ['annual', 'sick', 'casual', 'unpaid', 'compassionate']
export const TYPE_LABEL: Record<LeaveType, string> = {
  annual: 'Annual leave', sick: 'Sick leave', casual: 'Casual leave', unpaid: 'Unpaid leave', compassionate: 'Compassionate leave',
}
/** The database's longest leave period (calendar days from first to last day). */
export const MAX_LEAVE_SPAN_DAYS = 400
/** Longest length the assistant accepts in "for N days" (the form handles anything the database allows). */
export const MAX_DURATION_DAYS = 400
/** A last day without a year may roll into the next year only if the range stays this short. */
const MAX_YEAR_WRAP_DAYS = 92

const NUMBER_WORDS: Record<string, number> = { one: 1, two: 2, three: 3, four: 4, five: 5, six: 6, seven: 7, eight: 8, nine: 9, ten: 10 }
const EVENT_WORDS = '(deadline|due date|release|launch|go[- ]live|delivery|handover|milestone)'
const OFFSET = String.raw`((?:a\s+)?couple(?:\s+of)?|(?:a\s+)?few|\d+|one|two|three|four|five)`
const MONTH_RE = '(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)'
const WEEKDAY_RE = '(monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tues?|wed|thu(?:rs?)?|fri|sat|sun)'
const WEEKDAY_NAMES = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday']
const CONNECTOR = /\s(to|until|till|through|-|and)\s/

/* ------------------------------------------------------------------ */

export function parseLeaveRequest(text: string, ctx: ParseContext, answers: Answers = {}): ParseResult {
  try {
    return parseInner(text, ctx, answers)
  } catch (e) {
    if (e instanceof CalendarRangeError) return outsideCalendar(e, ctx)
    throw e
  }
}

function outsideCalendar(e: CalendarRangeError, ctx: ParseContext): ParseResult {
  if (e.side === 'before') {
    return { kind: 'reject', reason: `That works out to ${formatLong(e.date)}, which is in the past. Leave must start today or later.`, suggestion: 'If you were away that day, speak to your manager or HR.' }
  }
  return {
    kind: 'reject',
    reason: `That works out to a date after ${formatLong(ctx.calendar.to)}, which is further ahead than the assistant can check.`,
    suggestion: 'Choose dates sooner than that, or use the leave form below, which takes any date.',
  }
}

function parseInner(text: string, ctx: ParseContext, answers: Answers): ParseResult {
  const cal = ctx.calendar
  const today = ctx.today
  const t0 = ' ' + text.toLowerCase().replace(/[,!?;]/g, ' ').replace(/\s+/g, ' ') + ' '
  let t = t0
  const questions: Question[] = []
  const understood: string[] = []
  const notes: string[] = []
  const alternatives: { label: string; answers: Answers }[] = []

  // 1. Refuse what can't be one leave request.
  if (/\b(every|each)\s+(day|week|month|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b|\bforever\b|\bindefinitely\b|\bpermanently\b/.test(t)) {
    return {
      kind: 'reject',
      reason: "Recurring or open-ended leave can't be requested as one leave request.",
      suggestion: 'Ask for one block of dates, for example "annual leave Friday 11 December". For a regular arrangement, speak to HR.',
    }
  }

  // Answers from earlier questions (the server has already checked their format).
  if (answers.startDate !== undefined && !isValidISO(answers.startDate)) return { kind: 'reject', reason: "That start date isn't a valid date." }
  if (answers.endDate !== undefined && !isValidISO(answers.endDate)) return { kind: 'reject', reason: "That last day isn't a valid date." }
  if (answers.duration !== undefined && !/^\d{1,3}$/.test(answers.duration)) return { kind: 'reject', reason: "That length isn't a valid number of days." }

  // 2. Leave type.
  const answeredType = LEAVE_TYPES.find((x) => x === answers.leaveType)
  const type = answeredType ?? detectLeaveType(t)
  if (type) understood.push(TYPE_LABEL[type])
  else questions.push({
    id: 'leaveType', kind: 'choice', text: 'What type of leave is this?',
    options: LEAVE_TYPES.map((x) => ({ label: TYPE_LABEL[x], value: x })),
  })

  // 3. Full or half day.
  let half: Half | undefined = (['none', 'AM', 'PM'] as Half[]).find((x) => x === answers.half)
  if (!half) {
    if (/\b(morning|first half)\b|\bam\b/.test(t)) half = 'AM'
    else if (/\b(afternoon|second half)\b|\bpm\b/.test(t)) half = 'PM'
    else if (/\bhalf[ -]?day\b/.test(t)) {
      questions.push({
        id: 'half', kind: 'choice', text: 'Which half of the day?',
        options: [{ label: 'Morning', value: 'AM' }, { label: 'Afternoon', value: 'PM' }],
      })
    } else half = 'none'
  }
  if (half === 'AM') understood.push('Morning only')
  if (half === 'PM') understood.push('Afternoon only')

  // 4. First day / last day. "after the PAY release" is taken out of the text first, so its
  //    words ("a couple of days after …") are never read again as the length of the leave.
  const phrase = findEventPhrase(t)
  if (phrase) t = t.replace(phrase.matched, ' ')

  let start: ISODate | undefined = answers.startDate
  let fixedEnd: ISODate | undefined = answers.endDate
  let event: EventInfo | undefined

  if (phrase && !answers.startDate) {
    const o = resolveEventPhrase(phrase, t0, ctx, answers.event)
    if (o.type === 'ask') questions.push(...o.questions)
    else {
      event = toEventInfo(o.event)
      notes.push(`${describeEvent(o.event)} is ${formatLong(o.event.date)}.`)
      if (o.as === 'end') fixedEnd = fixedEnd ?? o.date
      else start = o.date
    }
  } else {
    const found = findDates(t, today)
    const hits = found.hits
    if (!answers.startDate) {
      if (found.ambiguousNumeric) {
        questions.push({
          id: 'startDate', kind: 'choice',
          text: `"${found.ambiguousNumeric.raw}" could mean two different dates. Which one?`,
          options: found.ambiguousNumeric.options.map((d) => ({ label: formatLong(d), value: d })),
        })
      } else if (hits.length > 0) {
        const r = resolveStartHit(hits[0], today)
        if (r.date) {
          start = r.date
          notes.push(...r.notes)
          if (r.alternative) alternatives.push({ label: `Did you mean ${formatLong(r.alternative)}?`, answers: { ...answers, startDate: r.alternative } })
        } else {
          questions.push({ id: 'startDate', kind: 'date', text: `${r.problem} Which day should your leave start?`, min: today, max: cal.to })
        }
      } else {
        questions.push({ id: 'startDate', kind: 'date', text: 'Which day should your leave start?', min: today, max: cal.to })
      }
    }
    // A second date joined to the first ("… to …") is the last day. A start given in an answer
    // keeps the last day written in the text, so correcting one end never loses the other.
    if (!fixedEnd && start) {
      const endHit = hits[1]
      if (endHit && ((endHit.kind === 'md' && endHit.joined) || CONNECTOR.test(t))) {
        const r = resolveEndHit(endHit, start, today)
        if (r.date) {
          fixedEnd = r.date
          notes.push(...r.notes)
        } else {
          questions.push({ id: 'endDate', kind: 'date', text: `${r.problem} Which day should your leave end?`, min: start, max: cal.to })
        }
      }
    }
  }

  // A last day before the first day is never swapped, dropped or turned into one day: ask.
  const reversed = Boolean(start && fixedEnd && fixedEnd < start)
  if (reversed) {
    questions.push(
      {
        id: 'endDate', kind: 'date', min: start, max: cal.to,
        text: `The last day (${formatLong(fixedEnd!)}) is before the first day (${formatLong(start!)}). I won't guess which one is wrong. Which last day did you mean?`,
      },
      { id: 'startDate', kind: 'date', min: today, max: cal.to, text: 'Or, if the first day is the one that is wrong, which day should your leave start?' },
    )
  }

  // 5. Length (only when we don't already have an end date).
  let days: number | undefined
  let weeks: number | undefined
  if (half === 'AM' || half === 'PM') days = 0.5
  else if (answers.duration !== undefined) days = Number(answers.duration)
  else if (!(start && fixedEnd) && !reversed) {
    const d = detectDuration(t)
    if (d.kind === 'exact') days = d.days
    else if (d.kind === 'weeks') weeks = d.weeks
    else if (d.kind === 'ambiguous') {
      questions.push({
        id: 'duration', kind: 'choice', text: `How many working days is "${d.word}"?`,
        options: d.options.map((n) => ({ label: `${n} days`, value: String(n) })),
      })
    } else if (d.kind === 'toolong') {
      return { kind: 'reject', reason: `That is longer than one leave request can be (up to ${MAX_LEAVE_SPAN_DAYS} days from first to last day).`, suggestion: 'Split it into shorter requests, or speak to HR.' }
    } else {
      days = 1
      notes.push('No length given, so this is set to 1 working day. Change it in the form if you need more.')
    }
  }
  if (days !== undefined && (days < 0.5 || days > MAX_DURATION_DAYS)) {
    return { kind: 'reject', reason: `Leave of ${days} days isn't possible. A request can be from half a day up to ${MAX_LEAVE_SPAN_DAYS} days from first to last day.` }
  }

  if (questions.length > 0) return { kind: 'clarify', questions, understood }

  // 6. Exact dates, using the employee's own working days.
  if (days === undefined && weeks !== undefined) {
    const perWeek = cal.scheduledPerWeek((start ?? fixedEnd)!)
    if (perWeek === 0) return { kind: 'reject', reason: 'Your schedule has no working days in that week, so a week of leave cannot be worked out.' }
    days = weeks * perWeek
    if (days > MAX_DURATION_DAYS) return { kind: 'reject', reason: `That is longer than one leave request can be (up to ${MAX_LEAVE_SPAN_DAYS} days from first to last day).` }
    notes.push(`A week is counted as ${perWeek} working day${perWeek === 1 ? '' : 's'}, the days in your own schedule.`)
  }
  if (!start && fixedEnd && days) start = cal.addWorkingDays(fixedEnd, -(Math.ceil(days) - 1))
  if (!start) return { kind: 'clarify', questions: [{ id: 'startDate', kind: 'date', text: 'Which day should your leave start?', min: today, max: cal.to }], understood }

  if (start < today) {
    return { kind: 'reject', reason: `${formatLong(start)} is in the past. Leave must start today or later.`, suggestion: 'If you were away that day, speak to your manager or HR.' }
  }
  if (!cal.isWorking(start)) {
    const nwd = cal.nextWorkingDay(start)
    const why = cal.holidayName(start) ? `a company holiday (${cal.holidayName(start)})` : 'not one of your working days'
    return {
      kind: 'clarify', understood,
      questions: [{
        id: 'startDate', kind: 'choice',
        text: `${formatLong(start)} is ${why}, so it doesn't need leave. Start on your next working day instead?`,
        options: [{ label: formatLong(nwd), value: nwd }],
      }],
    }
  }

  if (half !== 'none' && fixedEnd && fixedEnd !== start) {
    return { kind: 'reject', reason: 'Half-day leave must be a single day.', suggestion: 'Choose one day for the half day, or ask for full days.' }
  }
  if (half !== 'none' && cal.sessionMinutes(start, half as 'AM' | 'PM') === 0) {
    return {
      kind: 'reject',
      reason: `The ${half === 'AM' ? 'morning' : 'afternoon'} session on ${formatLong(start)} has no scheduled working time in your working schedule, so it can't be taken as half-day leave.`,
      suggestion: `Try the ${half === 'AM' ? 'afternoon' : 'morning'} instead, or ask for a full day.`,
    }
  }

  const end = fixedEnd ?? (half !== 'none' ? start : cal.endAfterWorkingDays(start, Math.ceil(days ?? 1)))
  if (daysBetween(start, end) > MAX_LEAVE_SPAN_DAYS) {
    return { kind: 'reject', reason: `That runs ${daysBetween(start, end) + 1} days from first to last day. One leave request can cover at most ${MAX_LEAVE_SPAN_DAYS + 1}.`, suggestion: 'Split it into shorter requests.' }
  }

  const draft: LeaveDraft = {
    type: type!, start_date: start, end_date: end, half: half!,
    days: half === 'none' ? cal.countWorkingDays(start, end) : 0.5,
  }
  if (draft.days === 0) return { kind: 'reject', reason: 'Those dates contain no working days in your schedule (days off and holidays only), so no leave is needed.' }

  const range = draft.start_date === draft.end_date ? formatLong(draft.start_date) : `${formatLong(draft.start_date)} to ${formatLong(draft.end_date)}`
  const part = draft.half === 'none' ? (draft.days > 1 ? 'full days' : 'full day') : draft.half === 'AM' ? 'morning only' : 'afternoon only'
  return {
    kind: 'confirm', draft, notes, alternatives, event,
    summary: `${range} · ${part} · ${TYPE_LABEL[draft.type]} · ${draft.days} working day${draft.days === 1 ? '' : 's'}`,
  }
}

/* ------------------------------------------------------------------ */
/* Helpers                                                             */

function detectLeaveType(t: string): LeaveType | undefined {
  if (/\b(unpaid|no[- ]pay)\b/.test(t)) return 'unpaid'
  if (/\b(compassionate|bereavement|funeral|passed away)\b/.test(t)) return 'compassionate'
  if (/\b(sick|ill|unwell|doctor|medical|fever|hospital)\b/.test(t)) return 'sick'
  if (/\b(annual|vacation|holiday|trip|travel)\b/.test(t)) return 'annual'
  if (/\b(casual|personal|errand|family matter)\b/.test(t)) return 'casual'
  return undefined
}

function wordToNumber(w: string): number | undefined {
  if (/^\d+$/.test(w)) return Number(w)
  return NUMBER_WORDS[w]
}

type Duration =
  | { kind: 'exact'; days: number }
  | { kind: 'weeks'; weeks: number }
  | { kind: 'ambiguous'; word: string; options: number[] }
  | { kind: 'toolong' }
  | { kind: 'none' }

function detectDuration(t: string): Duration {
  const n = t.match(/\bfor\s+(\d{1,5}|one|two|three|four|five|six|seven|eight|nine|ten)\s+(?:working\s+)?days?\b/)
  if (n) {
    const days = wordToNumber(n[1])!
    return days > MAX_DURATION_DAYS ? { kind: 'toolong' } : { kind: 'exact', days }
  }
  const w = t.match(/\b(\d{1,3}|one|two|three|four|five|six|seven|eight|nine|ten|a)\s+weeks?\b/)
  if (w) {
    const weeks = w[1] === 'a' ? 1 : wordToNumber(w[1])!
    return weeks > 60 ? { kind: 'toolong' } : { kind: 'weeks', weeks }
  }
  const c = t.match(/\b(?:a\s+)?couple(?:\s+of)?\s+days\b/)
  if (c) return { kind: 'ambiguous', word: c[0].trim(), options: [2, 3] }
  const f = t.match(/\b(?:a\s+)?few\s+days\b/)
  if (f) return { kind: 'ambiguous', word: f[0].trim(), options: [2, 3, 4] }
  return { kind: 'none' }
}

/* ---------- project events ("after the PAY release") ---------- */

interface EventPhrase {
  matched: string
  offsetWord?: string
  relation: 'after' | 'before' | 'on'
  qualifier: string
  word: string
}

function findEventPhrase(t: string): EventPhrase | undefined {
  const re = new RegExp(
    String.raw`(?:${OFFSET}\s+(?:working\s+)?days?\s+)?\b(after|following|before|on)\s+(?:the\s+|our\s+|my\s+)?((?:(?!(?:after|following|before|on)\s)[a-z0-9.&'-]+\s+){0,4}?)${EVENT_WORDS}\b`,
  )
  const m = t.match(re)
  if (!m) return undefined
  return {
    matched: m[0],
    offsetWord: m[1]?.trim() || undefined,
    relation: m[2] === 'following' ? 'after' : (m[2] as 'after' | 'before' | 'on'),
    qualifier: m[3].trim(),
    word: m[4].replace(/[- ]+/g, ' '),
  }
}

type EventOutcome =
  | { type: 'ok'; event: DatedEvent; as: 'start' | 'end'; date: ISODate }
  | { type: 'ask'; questions: Question[] }

const STOP = new Set(['the', 'our', 'my', 'a', 'an', 'of', 'and'])
const words = (s: string) => s.toLowerCase().split(/[^a-z0-9]+/).filter((w) => w && !STOP.has(w))

function toEventInfo(e: DatedEvent): EventInfo {
  return { id: e.id, code: e.code, projectName: e.projectName, name: e.name, kind: e.kind, kindLabel: EVENT_KIND_LABEL[e.kind], date: e.date }
}

function eventOption(e: DatedEvent) {
  return { label: `${describeEvent(e)} — ${formatLong(e.date)}`, value: e.id }
}

/**
 * Finds the one project event the request means. A deadline is only a deadline and a release only
 * a release milestone: if what was asked for does not exist the answer is a question, never the
 * other kind of date. An event the employee picks from a list is used as they chose it, and the
 * confirmation names it.
 */
function resolveEventPhrase(p: EventPhrase, fullText: string, ctx: ParseContext, chosenId?: string): EventOutcome {
  if (ctx.events === null) {
    throw new AssistUnavailableError("Your project dates could not be loaded, so I can't count from a project event right now.", 'events')
  }
  const today = ctx.today
  const cal = ctx.calendar
  const inWindow = (e: DatedEvent) => e.date >= today && cal.covers(e.date)
  const upcomingAll = ctx.events.filter(inWindow)

  let event: DatedEvent | undefined
  const chosen = chosenId ? upcomingAll.find((e) => e.id === chosenId) : undefined
  if (chosen) event = chosen // the employee chose it explicitly; the preview names its type and date
  else {
    const kinds = kindsForWord(p.word)
    const named = ctx.projects.filter((pr) => fullText.includes(` ${pr.code.toLowerCase()} `) || fullText.includes(pr.name.toLowerCase()))
    const pool = named.length > 0 ? ctx.events.filter((e) => named.some((pr) => pr.id === e.projectId)) : ctx.events
    const ofKind = pool.filter((e) => kinds.includes(e.kind))
    let candidates = ofKind.filter(inWindow)

    // "the beta release": narrow by words of the milestone's own name
    const projectWords = new Set(named.flatMap((pr) => [...words(pr.code), ...words(pr.name)]))
    const qualifier = words(p.qualifier).filter((w) => !projectWords.has(w))
    if (qualifier.length > 0 && candidates.length > 1) {
      const narrowed = candidates.filter((e) => qualifier.every((w) => words(e.name).includes(w)))
      if (narrowed.length > 0) candidates = narrowed
    }

    if (candidates.length === 0) {
      const label = named.length === 1 ? `${named[0].code} ${p.word}` : p.word
      const past = ofKind.filter((e) => e.date < today).sort((a, b) => b.date.localeCompare(a.date))[0]
      const others = ctx.events.filter(inWindow).sort((a, b) => a.date.localeCompare(b.date) || a.code.localeCompare(b.code)).slice(0, 8)
      const qs: Question[] = []
      qs.push({
        id: 'startDate', kind: 'date', min: today, max: cal.to,
        text: `I couldn't find an upcoming ${label} on ${named.length === 1 ? 'that project' : 'your projects'}${past ? ` (the last one, ${past.name === 'Project deadline' ? 'the deadline' : `“${past.name}”`}, was ${formatLong(past.date)})` : ''}. I won't use a different date in its place. Which day should your leave start?`,
      })
      if (others.length > 0) {
        qs.unshift({ id: 'event', kind: 'choice', text: `Or count from one of these project dates instead (you choose; I don't substitute one):`, options: others.map(eventOption) })
      }
      return { type: 'ask', questions: qs }
    }
    if (candidates.length > 1) {
      return {
        type: 'ask',
        questions: [{ id: 'event', kind: 'choice', text: `Which ${p.word} do you mean?`, options: candidates.sort((a, b) => a.date.localeCompare(b.date) || a.code.localeCompare(b.code)).map(eventOption) }],
      }
    }
    event = candidates[0]
  }

  if (p.relation === 'on') return { type: 'ok', event, as: 'start', date: event.date }
  const sign = p.relation === 'after' ? 1 : -1
  const as = p.relation === 'after' ? 'start' : 'end'
  if (!p.offsetWord) return { type: 'ok', event, as, date: cal.addWorkingDays(event.date, sign) }
  const exact = wordToNumber(p.offsetWord)
  if (exact !== undefined) return { type: 'ok', event, as, date: cal.addWorkingDays(event.date, sign * exact) }
  const counts = /couple/.test(p.offsetWord) ? [2, 3] : [2, 3, 4]
  return {
    type: 'ask',
    questions: [{
      id: 'startDate', kind: 'choice',
      text: `${describeEvent(event)} is ${formatLong(event.date)}. "${p.offsetWord} days ${p.relation}" could mean different days (counting your working days). Which ${p.relation === 'after' ? 'start' : 'end'} date did you mean?`,
      options: counts.map((n) => { const d = cal.addWorkingDays(event.date, sign * n); return { label: formatLong(d), value: d } }),
    }],
  }
}

/* ---------- dates in the text ---------- */

type Hit =
  | { kind: 'date'; date: ISODate; start: number; end: number; raw: string } // ISO, "tomorrow", resolved d/m
  | { kind: 'md'; month: number; day: number; year?: number; joined?: boolean; start: number; end: number; raw: string } // "24 December", year only if written; joined = "24 to 28 December" 
  | { kind: 'weekday'; qualifier?: string; weekday: number; start: number; end: number; raw: string }

function findDates(t: string, today: ISODate): { hits: Hit[]; ambiguousNumeric?: { raw: string; options: ISODate[] } } {
  const out: Hit[] = []
  const taken = (s: number, e: number) => out.some((o) => s < o.end && e > o.start)
  let ambiguousNumeric: { raw: string; options: ISODate[] } | undefined

  // "11/12" — day/month or month/day? Ask unless only one reading is in the future.
  const num = /\b(\d{1,2})\/(\d{1,2})(?:\/(\d{2,4}))?\b/.exec(t)
  if (num) {
    const a = Number(num[1]), b = Number(num[2])
    const y = num[3] ? Number(num[3].length === 2 ? '20' + num[3] : num[3]) : Number(today.slice(0, 4))
    const opts = [makeISO(y, b - 1, a), makeISO(y, a - 1, b)].filter((d): d is ISODate => !!d && d >= today)
    const unique = Array.from(new Set(opts))
    if (unique.length > 1) ambiguousNumeric = { raw: num[0], options: unique }
    else if (unique.length === 1) out.push({ kind: 'date', date: unique[0], start: num.index, end: num.index + num[0].length, raw: num[0] })
  }

  const patterns: [RegExp, (m: RegExpExecArray) => Hit[]][] = [
    // "24 to 28 December [2026]" — two days sharing a month (and year)
    [new RegExp(String.raw`\b(\d{1,2})(?:st|nd|rd|th)?\s*(?:to|-|until|till|through)\s*(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?${MONTH_RE}\b(?:\s+(\d{4}))?`, 'g'), (m) => {
      const mIdx = monthIndex(m[3]); const y = m[4] ? Number(m[4]) : undefined
      const s = m.index, firstEnd = s + m[1].length
      return [
        { kind: 'md', month: mIdx, day: Number(m[1]), year: y, start: s, end: firstEnd, raw: m[1] + ' ' + m[3] },
        { kind: 'md', month: mIdx, day: Number(m[2]), year: y, joined: true, start: firstEnd, end: s + m[0].length, raw: m[2] + ' ' + m[3] },
      ]
    }],
    [/\b(\d{4})-(\d{2})-(\d{2})\b/g, (m) => (isValidISO(m[0]) ? [{ kind: 'date', date: m[0], start: m.index, end: m.index + m[0].length, raw: m[0] }] : [])],
    [new RegExp(String.raw`\b(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?${MONTH_RE}\b(?:\s+(\d{4}))?`, 'g'), (m) => [{ kind: 'md', month: monthIndex(m[2]), day: Number(m[1]), year: m[3] ? Number(m[3]) : undefined, start: m.index, end: m.index + m[0].length, raw: m[0].trim() }]],
    [new RegExp(String.raw`\b${MONTH_RE}\s+(\d{1,2})(?:st|nd|rd|th)?\b(?:\s+(\d{4}))?`, 'g'), (m) => [{ kind: 'md', month: monthIndex(m[1]), day: Number(m[2]), year: m[3] ? Number(m[3]) : undefined, start: m.index, end: m.index + m[0].length, raw: m[0].trim() }]],
    [/\bday after tomorrow\b/g, (m) => [{ kind: 'date', date: '@+2', start: m.index, end: m.index + m[0].length, raw: m[0] }]],
    [/\btomorrow\b/g, (m) => [{ kind: 'date', date: '@+1', start: m.index, end: m.index + m[0].length, raw: m[0] }]],
    [/\btoday\b/g, (m) => [{ kind: 'date', date: '@+0', start: m.index, end: m.index + m[0].length, raw: m[0] }]],
    [new RegExp(String.raw`\b(?:(this|next|coming)\s+)?${WEEKDAY_RE}\b`, 'g'), (m) => [{ kind: 'weekday', qualifier: m[1], weekday: weekdayIndex(m[2]), start: m.index, end: m.index + m[0].length, raw: m[0] }]],
  ]

  for (const [re, fn] of patterns) {
    let m: RegExpExecArray | null
    while ((m = re.exec(t))) {
      const hs = fn(m)
      if (hs.length === 0) continue
      const s = Math.min(...hs.map((h) => h.start)), e = Math.max(...hs.map((h) => h.end))
      if (taken(s, e)) continue // e.g. "tomorrow" inside "day after tomorrow", "may" inside "11 may"
      out.push(...hs)
    }
  }
  out.sort((a, b) => a.start - b.start)
  return { hits: out, ambiguousNumeric }
}

type Resolved = { date?: ISODate; notes: string[]; alternative?: ISODate; problem: string }

/** Relative words were stored as "@+N"; they are measured from today. */
function absolute(d: string, today: ISODate): ISODate {
  return d.startsWith('@+') ? addDays(today, Number(d.slice(2))) : d
}

/** The first day: a written year is kept; no year = this year, or next year if the date has passed. */
function resolveStartHit(h: Hit, today: ISODate): Resolved {
  if (h.kind === 'date') return { date: absolute(h.date, today), notes: [], problem: '' }
  if (h.kind === 'weekday') {
    const r = resolveWeekday(h.qualifier, h.weekday, today)
    return { date: r.date, notes: r.notes, alternative: r.alternative, problem: '' }
  }
  const thisYear = Number(today.slice(0, 4))
  if (h.year !== undefined) {
    const d = makeISO(h.year, h.month, h.day)
    return d ? { date: d, notes: [], problem: '' } : { notes: [], problem: `"${h.raw}" isn't a real date.` }
  }
  const d = makeISO(thisYear, h.month, h.day)
  if (d && d >= today) return { date: d, notes: [], problem: '' }
  const next = makeISO(thisYear + 1, h.month, h.day)
  if (next) {
    return { date: next, notes: [d ? `No year given and that date has passed this year, so it's read as ${thisYear + 1}.` : `No year given, so it's read as ${thisYear + 1}.`], problem: '' }
  }
  return { notes: [], problem: `"${h.raw}" isn't a real date.` }
}

/**
 * The last day, read in relation to the first day. A written year is kept. With no year it is the first
 * day's year, and only a range running over New Year (earlier month, short range) moves to the next year.
 * A range that still ends before it starts is returned as it is, for the caller to ask about.
 */
function resolveEndHit(h: Hit, start: ISODate, today: ISODate): Resolved {
  if (h.kind === 'date') return { date: absolute(h.date, today), notes: [], problem: '' }
  if (h.kind === 'weekday') {
    if (h.qualifier === 'next') {
      const r = resolveWeekday(h.qualifier, h.weekday, today)
      return { date: r.date, notes: r.notes, problem: '' }
    }
    // "from Monday to Friday": the first such weekday on or after the first day
    return { date: addDays(start, (h.weekday - weekdayOf(start) + 7) % 7), notes: [], problem: '' }
  }
  if (h.year !== undefined) {
    const d = makeISO(h.year, h.month, h.day)
    return d ? { date: d, notes: [], problem: '' } : { notes: [], problem: `"${h.raw}" isn't a real date.` }
  }
  const startYear = Number(start.slice(0, 4))
  const sameYear = makeISO(startYear, h.month, h.day)
  if (!sameYear) return { notes: [], problem: `"${h.raw}" isn't a real date in ${startYear}.` }
  if (sameYear >= start) return { date: sameYear, notes: [], problem: '' }
  const startMonth = Number(start.slice(5, 7)) - 1
  const wrapped = makeISO(startYear + 1, h.month, h.day)
  if (wrapped && h.month < startMonth && daysBetween(start, wrapped) <= MAX_YEAR_WRAP_DAYS) {
    return { date: wrapped, notes: [`No year given for the last day, so "${h.raw}" is read as ${startYear + 1}: the first one after your first day.`], problem: '' }
  }
  return { date: sameYear, notes: [], problem: '' } // before the first day: asked about, never moved to another year
}

function resolveWeekday(qualifier: string | undefined, wd: number, today: ISODate) {
  const coming = addDays(today, (wd - weekdayOf(today) + 7) % 7) // soonest, today included
  if (qualifier !== 'next') return { date: coming, notes: [] as string[], alternative: undefined as ISODate | undefined }

  const nextWeek = addDays(mondayOf(today), 7 + ((wd + 6) % 7))
  const dayName = WEEKDAY_NAMES[wd]
  return {
    date: nextWeek,
    notes: [`"Next ${dayName}" is read as the ${dayName} of next week.`],
    alternative: coming !== nextWeek && coming >= today ? coming : undefined,
  }
}
