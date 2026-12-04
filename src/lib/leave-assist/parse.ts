// Leave assistant: turns a plain-language request ("annual leave next Friday",
// "2 days after the PAY deadline") into exact dates for the leave form.
//
// It returns one of three outcomes:
//   confirm → exact dates worked out. They are only copied into the leave form;
//             the employee still checks them, adds a reason and presses Submit.
//   clarify → something is missing or ambiguous: ask, never guess.
//   reject  → the request can't be done: say why and suggest a valid alternative.
//
// It saves nothing. The normal saveLeave action and the database (migrations
// 0003–0005) still run every check when the form is submitted.
//
// Documented date rules (also shown in the help text):
//   "Friday" / "this Friday" / "coming Friday" = the soonest Friday from today (today included)
//   "next Friday" = the Friday in NEXT calendar week (weeks run Mon–Sun); if that differs
//                   from the coming Friday, the other date is offered as a one-tap alternative
//   A date without a year = this year, or next year if that date has already passed
//   "11/12" style dates are ambiguous (11 Dec or 12 Nov?) → always asked
//   No length given = 1 working day, shown before the form is filled
//   "after the deadline / release" = the deadline of one of the employee's own projects

import {
  type ISODate, addDays, countWorkingDays, endAfterWorkingDays, formatLong, isValidISO,
  isWorkingDay, makeISO, monthIndex, mondayOf, nextWorkingDay, weekdayIndex, weekdayOf,
} from './dates'
import type { LeaveType } from '../types'

export type Half = 'none' | 'AM' | 'PM'
export type QuestionId = 'startDate' | 'duration' | 'leaveType' | 'half' | 'event'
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
}

export type ParseResult =
  | { kind: 'confirm'; draft: LeaveDraft; summary: string; notes: string[]; alternatives: { label: string; answers: Answers }[] }
  | { kind: 'clarify'; questions: Question[]; understood: string[] }
  | { kind: 'reject'; reason: string; suggestion?: string }

/** A dated thing the employee might refer to — in this app, a project deadline. */
export interface DatedEvent {
  id: string
  code: string // e.g. "PAY"
  name: string // e.g. "Payroll Revamp"
  date: ISODate
}

export interface ParseContext {
  today: ISODate // company time zone, from the server
  holidays: Set<ISODate> // public.holidays
  events: DatedEvent[] // the employee's own active projects with a future deadline
  /** remaining days per type from leave_balance(); null = no limit; missing = unknown (the database still checks) */
  balance: Partial<Record<LeaveType, number | null>>
}

const LEAVE_TYPES: LeaveType[] = ['annual', 'sick', 'casual', 'unpaid', 'compassionate']
const TYPE_LABEL: Record<LeaveType, string> = {
  annual: 'Annual leave', sick: 'Sick leave', casual: 'Casual leave', unpaid: 'Unpaid leave', compassionate: 'Compassionate leave',
}
const NUMBER_WORDS: Record<string, number> = { one: 1, two: 2, three: 3, four: 4, five: 5, six: 6, seven: 7, eight: 8, nine: 9, ten: 10 }
const EVENT_WORDS = '(deadline|release|launch|go[- ]live|delivery|handover|due date)'
const OFFSET = String.raw`((?:a\s+)?couple(?:\s+of)?|(?:a\s+)?few|\d+|one|two|three|four|five)`
const MONTH_RE = '(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)'
const WEEKDAY_RE = '(monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tues?|wed|thu(?:rs?)?|fri|sat|sun)'
const WEEKDAY_NAMES = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday']

/* ------------------------------------------------------------------ */

export function parseLeaveRequest(text: string, ctx: ParseContext, answers: Answers = {}): ParseResult {
  let t = ' ' + text.toLowerCase().replace(/[,!?;]/g, ' ').replace(/\s+/g, ' ') + ' '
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

  // 4. Start date (or, for "before the deadline", a fixed end date).
  let start: ISODate | undefined
  let fixedEnd: ISODate | undefined

  if (answers.startDate) {
    if (!isValidISO(answers.startDate)) return { kind: 'reject', reason: "That start date isn't a valid date." }
    start = answers.startDate
  } else {
    const ev = matchEvent(t, ctx, answers.event)
    if (ev) {
      t = t.replace(ev.matchedText, ' ') // so "a couple of days after…" isn't read again as a length
      if (ev.kind === 'unknown') {
        questions.push({
          id: 'startDate', kind: 'date',
          text: `I couldn't find an upcoming ${ev.word} on your projects. Which day should your leave start?`,
        })
      } else if (ev.kind === 'whichEvent') {
        questions.push({
          id: 'event', kind: 'choice', text: `Which ${ev.word} do you mean?`,
          options: ev.events.map((e) => ({ label: `${e.code} · ${e.name} (${formatLong(e.date)})`, value: e.id })),
        })
      } else if (ev.kind === 'ambiguousOffset') {
        questions.push({
          id: 'startDate', kind: 'choice',
          text: `The ${ev.event.code} deadline is ${formatLong(ev.event.date)}. "${ev.offsetWord}" could mean different days. Which start date did you mean?`,
          options: ev.options.map((d) => ({ label: formatLong(d), value: d })),
        })
      } else {
        notes.push(`${ev.event.code} · ${ev.event.name} deadline is ${formatLong(ev.event.date)}.`)
        if (ev.kind === 'before') fixedEnd = ev.date
        else start = ev.date
      }
    } else {
      const found = findDates(t, ctx.today)
      if (found.ambiguousNumeric) {
        questions.push({
          id: 'startDate', kind: 'choice',
          text: `"${found.ambiguousNumeric.raw}" could mean two different dates. Which one?`,
          options: found.ambiguousNumeric.options.map((d) => ({ label: formatLong(d), value: d })),
        })
      } else if (found.dates.length > 0) {
        start = found.dates[0].date
        notes.push(...found.dates[0].notes)
        const alt = found.dates[0].alternative
        if (alt) alternatives.push({ label: `Did you mean ${formatLong(alt)}?`, answers: { ...answers, startDate: alt } })
        if (found.dates.length > 1 && /\s(to|until|till|through|-|and)\s/.test(t)) fixedEnd = found.dates[1].date
      } else {
        questions.push({ id: 'startDate', kind: 'date', text: 'Which day should your leave start?' })
      }
    }
  }

  // 5. Length (only when we don't already have an end date).
  let days: number | undefined
  if (half === 'AM' || half === 'PM') days = 0.5
  else if (answers.duration && Number(answers.duration) > 0) days = Number(answers.duration)
  else if (!(start && fixedEnd)) {
    const d = detectDuration(t)
    if (d.kind === 'exact') days = d.days
    else if (d.kind === 'ambiguous') {
      questions.push({
        id: 'duration', kind: 'choice', text: `How many working days is "${d.word}"?`,
        options: d.options.map((n) => ({ label: `${n} days`, value: String(n) })),
      })
    } else {
      days = 1
      notes.push('No length given, so this is set to 1 working day. Change it in the form if you need more.')
    }
  }

  if (questions.length > 0) return { kind: 'clarify', questions, understood }

  // 6. Exact dates.
  if (!start && fixedEnd && days) start = addWorkingDays(fixedEnd, -(Math.ceil(days) - 1), ctx.holidays)
  if (!start) return { kind: 'clarify', questions: [{ id: 'startDate', kind: 'date', text: 'Which day should your leave start?' }], understood }

  if (start < ctx.today) {
    return { kind: 'reject', reason: `${formatLong(start)} is in the past. Leave must start today or later.`, suggestion: 'If you were away that day, speak to your manager or HR.' }
  }
  if (!isWorkingDay(start, ctx.holidays)) {
    const nwd = nextWorkingDay(start, ctx.holidays)
    return {
      kind: 'clarify', understood,
      questions: [{
        id: 'startDate', kind: 'choice',
        text: `${formatLong(start)} is a weekend or company holiday, so it doesn't need leave. Start on the next working day instead?`,
        options: [{ label: formatLong(nwd), value: nwd }],
      }],
    }
  }

  const end = fixedEnd && start <= fixedEnd ? fixedEnd
    : half !== 'none' ? start
    : endAfterWorkingDays(start, Math.ceil(days ?? 1), ctx.holidays)

  const draft: LeaveDraft = {
    type: type!, start_date: start, end_date: end, half: half!,
    days: half === 'none' ? countWorkingDays(start, end, ctx.holidays) : 0.5,
  }

  // 7. Balance (the database checks again on submit, including pending requests and overlaps).
  if (draft.days === 0) return { kind: 'reject', reason: 'Those dates contain no working days (weekends and holidays only), so no leave is needed.' }
  const remaining = ctx.balance[draft.type]
  if (typeof remaining === 'number' && draft.days > remaining) {
    const fit = Math.floor(remaining)
    return {
      kind: 'reject',
      reason: `This needs ${draft.days} working days of ${TYPE_LABEL[draft.type].toLowerCase()}, but you have ${remaining} left.`,
      suggestion: fit >= 1
        ? `You could take ${fit} day${fit === 1 ? '' : 's'}: ${formatLong(draft.start_date)} to ${formatLong(endAfterWorkingDays(draft.start_date, fit, ctx.holidays))}, or choose another leave type.`
        : 'Choose another leave type (for example unpaid leave) or speak to your manager.',
    }
  }

  const range = draft.start_date === draft.end_date ? formatLong(draft.start_date) : `${formatLong(draft.start_date)} to ${formatLong(draft.end_date)}`
  const part = draft.half === 'none' ? (draft.days > 1 ? 'full days' : 'full day') : draft.half === 'AM' ? 'morning only' : 'afternoon only'
  const bal = typeof remaining === 'number' ? ` (balance ${remaining} → ${remaining - draft.days})` : ''
  return {
    kind: 'confirm', draft, notes, alternatives,
    summary: `${range} · ${part} · ${TYPE_LABEL[draft.type]} · ${draft.days} working day${draft.days === 1 ? '' : 's'}${bal}`,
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
  | { kind: 'ambiguous'; word: string; options: number[] }
  | { kind: 'none' }

function detectDuration(t: string): Duration {
  const n = t.match(/\bfor\s+(\d+|one|two|three|four|five|six|seven|eight|nine|ten)\s+(?:working\s+)?days?\b/)
  if (n) return { kind: 'exact', days: wordToNumber(n[1])! }
  if (/\b(two|2)\s+weeks?\b/.test(t)) return { kind: 'exact', days: 10 }
  if (/\b(a|one|1)\s+week\b/.test(t)) return { kind: 'exact', days: 5 }
  const c = t.match(/\b(?:a\s+)?couple(?:\s+of)?\s+days\b/)
  if (c) return { kind: 'ambiguous', word: c[0].trim(), options: [2, 3] }
  const f = t.match(/\b(?:a\s+)?few\s+days\b/)
  if (f) return { kind: 'ambiguous', word: f[0].trim(), options: [2, 3, 4] }
  return { kind: 'none' }
}

/** Moves n working days forward (n > 0) or back (n < 0). */
function addWorkingDays(d: ISODate, n: number, holidays: Set<ISODate>): ISODate {
  let x = d
  const step = n >= 0 ? 1 : -1
  let left = Math.abs(n)
  while (left > 0) {
    x = addDays(x, step)
    if (isWorkingDay(x, holidays)) left--
  }
  return x
}

type EventMatch =
  | { kind: 'after' | 'before' | 'on'; event: DatedEvent; date: ISODate; matchedText: string }
  | { kind: 'ambiguousOffset'; event: DatedEvent; offsetWord: string; options: ISODate[]; matchedText: string }
  | { kind: 'whichEvent'; word: string; events: DatedEvent[]; matchedText: string }
  | { kind: 'unknown'; word: string; matchedText: string }

function matchEvent(t: string, ctx: ParseContext, chosenId?: string): EventMatch | undefined {
  const re = new RegExp(
    String.raw`(?:${OFFSET}\s+(?:working\s+)?days?\s+)?\b(after|following|before|on)\s+(?:the\s+|our\s+|my\s+)?((?:[a-z0-9.&'-]+\s+){0,4}?)${EVENT_WORDS}\b`,
  )
  const m = t.match(re)
  if (!m) return undefined
  const word = m[4].replace('-', ' ')

  const upcoming = ctx.events.filter((e) => e.date >= ctx.today)
  let candidates = upcoming
  if (chosenId) candidates = upcoming.filter((e) => e.id === chosenId)
  else {
    // Narrow to a project the user named ("the PAY deadline", "payroll revamp release").
    const named = upcoming.filter((e) => t.includes(` ${e.code.toLowerCase()} `) || t.includes(e.name.toLowerCase()))
    if (named.length > 0) candidates = named
  }
  if (candidates.length === 0) return { kind: 'unknown', word, matchedText: m[0] }
  if (candidates.length > 1) return { kind: 'whichEvent', word, events: candidates, matchedText: m[0] }
  const event = candidates[0]

  const relation = m[2] === 'following' ? 'after' : (m[2] as 'after' | 'before' | 'on')
  if (relation === 'on') return { kind: 'on', event, date: event.date, matchedText: m[0] }

  const offsetWord = m[1]?.trim()
  const sign = relation === 'after' ? 1 : -1
  if (!offsetWord) return { kind: relation, event, date: addWorkingDays(event.date, sign, ctx.holidays), matchedText: m[0] }
  const exact = wordToNumber(offsetWord)
  if (exact !== undefined) return { kind: relation, event, date: addWorkingDays(event.date, sign * exact, ctx.holidays), matchedText: m[0] }
  const counts = /couple/.test(offsetWord) ? [2, 3] : [2, 3, 4]
  return {
    kind: 'ambiguousOffset', event, offsetWord: `${offsetWord} days ${relation}`, matchedText: m[0],
    options: counts.map((n) => addWorkingDays(event.date, sign * n, ctx.holidays)),
  }
}

interface FoundDate { date: ISODate; notes: string[]; alternative?: ISODate; start: number; end: number }

function findDates(t: string, today: ISODate): { dates: FoundDate[]; ambiguousNumeric?: { raw: string; options: ISODate[] } } {
  const out: FoundDate[] = []
  const year = Number(today.slice(0, 4))
  const taken = (s: number, e: number) => out.some((o) => s < o.end && e > o.start)

  // "11/12" — day/month or month/day? Ask unless only one reading is in the future.
  const num = /\b(\d{1,2})\/(\d{1,2})(?:\/(\d{2,4}))?\b/.exec(t)
  if (num) {
    const a = Number(num[1]), b = Number(num[2])
    const y = num[3] ? Number(num[3].length === 2 ? '20' + num[3] : num[3]) : year
    const opts = [makeISO(y, b - 1, a), makeISO(y, a - 1, b)].filter((d): d is ISODate => !!d && d >= today)
    const unique = Array.from(new Set(opts))
    if (unique.length > 1) return { dates: [], ambiguousNumeric: { raw: num[0], options: unique } }
    if (unique.length === 1) out.push({ date: unique[0], notes: [], start: num.index, end: num.index + num[0].length })
  }

  type Hit = { date: ISODate; notes: string[]; alternative?: ISODate }
  const withYear = (mIdx: number, day: number, y?: string): Hit | undefined => {
    if (y) { const d = makeISO(Number(y), mIdx, day); return d ? { date: d, notes: [] } : undefined }
    const d = makeISO(year, mIdx, day)
    if (d && d < today) {
      const next = makeISO(year + 1, mIdx, day)
      return next ? { date: next, notes: [`No year given and that date has passed this year, so it's read as ${year + 1}.`] } : undefined
    }
    return d ? { date: d, notes: [] } : undefined
  }

  const patterns: [RegExp, (m: RegExpExecArray) => Hit | undefined][] = [
    [/\b(\d{4})-(\d{2})-(\d{2})\b/g, (m) => (isValidISO(m[0]) ? { date: m[0], notes: [] } : undefined)],
    [new RegExp(String.raw`\b(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?${MONTH_RE}\b(?:\s+(\d{4}))?`, 'g'), (m) => withYear(monthIndex(m[2]), Number(m[1]), m[3])],
    [new RegExp(String.raw`\b${MONTH_RE}\s+(\d{1,2})(?:st|nd|rd|th)?\b(?:\s+(\d{4}))?`, 'g'), (m) => withYear(monthIndex(m[1]), Number(m[2]), m[3])],
    [/\bday after tomorrow\b/g, () => ({ date: addDays(today, 2), notes: [] })],
    [/\btomorrow\b/g, () => ({ date: addDays(today, 1), notes: [] })],
    [/\btoday\b/g, () => ({ date: today, notes: [] })],
    [new RegExp(String.raw`\b(?:(this|next|coming)\s+)?${WEEKDAY_RE}\b`, 'g'), (m) => resolveWeekday(m[1], m[2], today)],
  ]

  for (const [re, fn] of patterns) {
    let m: RegExpExecArray | null
    while ((m = re.exec(t))) {
      const s = m.index, e = m.index + m[0].length
      if (taken(s, e)) continue // e.g. "tomorrow" inside "day after tomorrow", "may" inside "11 may"
      const r = fn(m)
      if (r) out.push({ ...r, start: s, end: e })
    }
  }
  out.sort((a, b) => a.start - b.start)
  return { dates: out }
}

function resolveWeekday(qualifier: string | undefined, name: string, today: ISODate) {
  const wd = weekdayIndex(name)
  const coming = addDays(today, (wd - weekdayOf(today) + 7) % 7) // soonest, today included
  if (qualifier !== 'next') return { date: coming, notes: [] as string[] }

  const nextWeek = addDays(mondayOf(today), 7 + ((wd + 6) % 7))
  const dayName = WEEKDAY_NAMES[wd]
  return {
    date: nextWeek,
    notes: [`"Next ${dayName}" is read as the ${dayName} of next week.`],
    alternative: coming !== nextWeek && coming >= today ? coming : undefined,
  }
}
