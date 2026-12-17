// Turns the database's own leave preview into the assistant's answer.
//
// The numbers here are NOT calculated by the assistant. public.leave_request_preview() (migration
// 0011) works out, with the employee's effective schedule and the company holidays, how many days a
// request takes from each calendar year and what each year still has left after counting approved and
// pending leave — the same figures the submit-time check (_assert_leave_balance) uses. This file
// only reads them, checks that they make sense, and says clearly which year is short.
//
// Rules carried over from the main workflow:
//   * each calendar year is compared on its own (31 Dec and 1 Jan are two separate years)
//   * a year is short when its remaining balance after this request would be below zero
//   * a leave type with no limit has an allowance of null in the policy — and the assistant only calls
//     it unlimited when the policy list says so. Missing allowance data is "unavailable", not "unlimited".
//   * the preview is information only: submitting runs the database checks again.

import { AssistUnavailableError } from './errors'
import type { WorkCalendar } from './calendar'
import { type ISODate, formatLong } from './dates'
import { TYPE_LABEL, type ParseResult, type YearBalance } from './parse'

type Confirm = Extract<ParseResult, { kind: 'confirm' }>

export interface PreviewData {
  days: number
  years: YearBalance[]
}

const num = (v: unknown): number | undefined => (typeof v === 'number' && Number.isFinite(v) ? v : undefined)
const EPS = 1e-9

const unavailable = (why: string): never => {
  throw new AssistUnavailableError(`Your leave balance could not be checked reliably (${why}), so I can't confirm these dates. The leave form below still works.`, 'balance')
}

/**
 * Validates leave_request_preview()'s answer for this request. Anything unexpected throws
 * AssistUnavailableError: the assistant never shows a confirmation without a verified balance.
 * Returns { refused } when the database itself says the request can't be previewed.
 */
export function readPreview(raw: unknown, draft: Confirm['draft'], cal: WorkCalendar): { data: PreviewData } | { refused: string } {
  if (!raw || typeof raw !== 'object') return unavailable('no answer')
  const r = raw as Record<string, unknown>
  if (typeof r.error === 'string' && r.error) return { refused: r.error }
  const days = num(r.days)
  if (days === undefined) return unavailable('no day count')
  if (Math.abs(days - draft.days) > EPS) {
    return unavailable(`the database counts ${days} day(s) but the dates worked out to ${draft.days}; your schedule may have just changed`)
  }
  if (!Array.isArray(r.years)) return unavailable('no yearly figures')

  const startYear = Number(draft.start_date.slice(0, 4))
  const endYear = Number(draft.end_date.slice(0, 4))
  const policy = cal.policy(draft.type)
  if (policy === undefined) return unavailable(`no ${draft.type} allowance is configured`)
  if (r.years.length !== endYear - startYear + 1) return unavailable('a calendar year is missing')

  const years: YearBalance[] = []
  let total = 0
  for (let i = 0; i < r.years.length; i++) {
    const y = r.years[i] as Record<string, unknown> | null
    if (!y || typeof y !== 'object') return unavailable('bad yearly figure')
    const year = num(y.year), requested = num(y.requested), approved = num(y.approved), pending = num(y.pending)
    if (year !== startYear + i || requested === undefined || requested < 0 || approved === undefined || pending === undefined) return unavailable('bad yearly figure')
    if (typeof y.unlimited !== 'boolean') return unavailable('unclear whether the leave type is limited')
    let allocated: number | null = null
    let remainingAfter: number | null = null
    if (y.unlimited) {
      // "unlimited" must be the configured policy, not just an absent number
      if (policy !== null) return unavailable('the allowance changed while checking')
      if (y.allocated !== null || y.remaining_after !== null) return unavailable('unlimited leave with a limit')
    } else {
      allocated = num(y.allocated) ?? null
      remainingAfter = num(y.remaining_after) ?? null
      if (allocated === null || remainingAfter === null) return unavailable('a limited leave type without a limit')
      if (policy === null || Math.abs(policy - allocated) > EPS) return unavailable('the allowance changed while checking')
      if (Math.abs(allocated - approved - pending - requested - remainingAfter) > EPS) return unavailable('the yearly figures do not add up')
    }
    total += requested
    years.push({ year, requested, allocated, approved, pending, remainingAfter, unlimited: y.unlimited, enough: y.unlimited || (remainingAfter as number) >= -EPS })
  }
  if (Math.abs(total - days) > EPS) return unavailable('the yearly figures do not add up to the total')
  return { data: { days, years } }
}

const plural = (n: number, w: string) => `${fmt(n)} ${w}${n === 1 ? '' : 's'}`
const fmt = (n: number) => String(Math.round(n * 10) / 10)

/** Adds the per-year breakdown, or turns the confirmation into a refusal that names the short year(s). */
export function applyBalance(result: Confirm, data: PreviewData, cal: WorkCalendar): ParseResult {
  const balance = data.years
  const short = balance.filter((b) => !b.enough)
  if (short.length === 0) return { ...result, balance }

  const label = TYPE_LABEL[result.draft.type].toLowerCase()
  const parts = short.map((b) => {
    const detail = `${fmt(b.allocated ?? 0)} allowed, ${fmt(b.approved)} approved, ${fmt(b.pending)} pending`
    if (b.requested === 0) return `in ${b.year} your ${label} is already over its allowance (${detail})`
    const left = Math.max((b.allocated ?? 0) - b.approved - b.pending, 0)
    return `in ${b.year} this request needs ${plural(b.requested, 'day')} but ${plural(left, 'day')} ${left === 1 ? 'is' : 'are'} left (${detail})`
  })
  const reason = `Not enough ${label}: ${parts.join('; ')}.`

  const fit = result.draft.half === 'none' ? suggestFit(result, balance, cal) : undefined
  const suggestion = fit ?? 'Choose another leave type (for example unpaid leave), shorten the request, or speak to your manager.'
  return { kind: 'reject', reason, suggestion, balance }
}

/**
 * "You could take N days" — the longest shorter request that keeps every year within its balance.
 * Uses the same calendar and the year balances the database reported; only a hint, the form still
 * goes through the database check.
 */
function suggestFit(result: Confirm, balance: YearBalance[], cal: WorkCalendar): string | undefined {
  const available = new Map<number, number>()
  for (const b of balance) if (!b.unlimited) available.set(b.year, (b.allocated ?? 0) - b.approved - b.pending)
  const { start_date: start } = result.draft
  const startYear = Number(start.slice(0, 4))
  try {
    for (let n = Math.floor(result.draft.days) - 1; n >= 1; n--) {
      const end: ISODate = cal.endAfterWorkingDays(start, n)
      let ok = true
      for (let y = startYear; y <= Number(end.slice(0, 4)); y++) {
        const room = available.get(y)
        if (room !== undefined && cal.countWorkingDays(start, end, y) > room + EPS) { ok = false; break }
      }
      if (ok) return `You could take ${plural(n, 'day')}: ${formatLong(start)}${end === start ? '' : ` to ${formatLong(end)}`}, or choose another leave type.`
    }
  } catch {
    return undefined
  }
  return undefined
}
