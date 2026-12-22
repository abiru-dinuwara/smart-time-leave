// Capacity forecast: scheduled time minus approved leave, per person per ISO week,
// from public.capacity_forecast() (update 0015). The database decides who is visible:
//   team    — an approver's validly assigned people (Manager, CHRO)
//   org     — everyone with a personal workflow (HR, CHRO)
//   project — a project's active team and its PM (HR, CHRO)
// Pending leave is shown separately: it may still be rejected, so it is a risk, not a loss.

import type { AppContext } from '@/lib/access/auth'
import { addDays, mondayOf, isIsoDate } from '@/lib/shared/dates'
import type { AppRole } from '@/lib/shared/types'
import { CAPACITY_SCOPES } from '@/lib/access/permissions'

export type CapacityScope = 'team' | 'org' | 'project'

export interface CapacityRow {
  user_id: string
  full_name: string
  department: string
  role: string
  week_start: string
  working_minutes: number
  leave_minutes: number
  pending_minutes: number
  available_minutes: number
}

export interface WeekSummary {
  week_start: string
  people: number
  working: number
  leave: number
  pending: number
  available: number
  /** available ÷ scheduled (1 when nobody is scheduled) */
  ratio: number
  /** available if every pending request were approved */
  ratioIfPending: number
  away: number // people with no available time that week although scheduled
  reduced: number // people below half of their scheduled time
}

export const SCOPE_LABEL: Record<CapacityScope, string> = { team: 'My team', org: 'Organisation', project: 'Project team' }

export function scopesFor(role: AppRole): CapacityScope[] {
  return [...CAPACITY_SCOPES[role]]
}

export const WEEK_CHOICES = [2, 4, 6, 8, 12] as const

export function horizon(today: string, weeks: number) {
  const from = mondayOf(today)
  return { from, to: addDays(from, weeks * 7 - 1) }
}

export async function fetchCapacity(
  supabase: AppContext['supabase'],
  from: string,
  to: string,
  scope: CapacityScope,
  project?: string | null,
): Promise<{ rows: CapacityRow[]; error: string | null }> {
  return fetchCapacityRows<CapacityRow>(supabase, 'capacity_forecast', { p_from: from, p_to: to, p_scope: scope, p_project: project ?? null })
}

export function summariseWeeks(rows: CapacityRow[]): WeekSummary[] {
  const by = new Map<string, CapacityRow[]>()
  for (const r of rows) {
    const list = by.get(r.week_start) ?? []
    list.push(r)
    by.set(r.week_start, list)
  }
  return Array.from(by.entries())
    .sort(([a], [b]) => a.localeCompare(b))
    .map(([week_start, list]) => {
      const sum = (k: keyof CapacityRow) => list.reduce((s, r) => s + Number(r[k] ?? 0), 0)
      const working = sum('working_minutes')
      const leave = sum('leave_minutes')
      const pending = sum('pending_minutes')
      const available = sum('available_minutes')
      return {
        week_start,
        people: list.length,
        working,
        leave,
        pending,
        available,
        ratio: working > 0 ? available / working : 1,
        ratioIfPending: working > 0 ? Math.max(0, available - pending) / working : 1,
        away: list.filter((r) => r.working_minutes > 0 && r.available_minutes === 0).length,
        reduced: list.filter((r) => r.working_minutes > 0 && r.available_minutes > 0 && r.available_minutes < r.working_minutes / 2).length,
      }
    })
}

/** Plain-language warnings for weeks that look short-staffed. */
export function capacityWarnings(weeks: WeekSummary[], fmtWeek: (iso: string) => string): string[] {
  const out: string[] = []
  for (const w of weeks) {
    if (w.working === 0) continue
    const pct = Math.round(w.ratio * 100)
    if (w.ratio < 0.7) {
      out.push(`Week of ${fmtWeek(w.week_start)}: only ${pct}% of scheduled time is available (${w.away} away all week, ${w.reduced} for more than half).`)
    } else if (w.ratioIfPending < 0.7) {
      out.push(`Week of ${fmtWeek(w.week_start)}: ${pct}% available now, but ${Math.round(w.ratioIfPending * 100)}% if the pending leave is approved.`)
    }
  }
  return out
}

export const pctTone = (r: number): 'g' | 'a' | 'r' => (r >= 0.85 ? 'g' : r >= 0.7 ? 'a' : 'r')

// ------------------------------------------------------------------ update 0023: the plan view

import type { PlanRow } from '@/lib/capacity/capacity-plan'

export type CapacityUnit = 'week' | 'month'
export const UNIT_LABEL: Record<CapacityUnit, string> = { week: 'Weekly', month: 'Monthly' }
/** How many weeks or months the matrix shows. The database refuses anything longer. */
export const SPAN_CHOICES: Record<CapacityUnit, readonly number[]> = { week: [4, 6, 8, 12, 16], month: [3, 6, 9, 12] }

const firstOfMonth = (iso: string) => `${iso.slice(0, 7)}-01`

/** Shift a month start by n months, staying on the 1st. */
export function addMonths(iso: string, n: number): string {
  const y = Number(iso.slice(0, 4))
  const m = Number(iso.slice(5, 7)) - 1 + n
  const ny = y + Math.floor(m / 12)
  const nm = ((m % 12) + 12) % 12
  return `${ny}-${String(nm + 1).padStart(2, '0')}-01`
}

/**
 * The window the matrix covers. Weeks start on the Monday of the anchor week; months on the 1st.
 * `offset` moves the whole window backwards or forwards, which is how the arrows navigate.
 */
export function planWindow(today: string, unit: CapacityUnit, span: number, offset: number): { from: string; to: string } {
  if (unit === 'month') {
    const from = addMonths(firstOfMonth(today), offset)
    return { from, to: addDays(addMonths(from, span), -1) }
  }
  const from = addDays(mondayOf(today), offset * 7)
  return { from, to: addDays(from, span * 7 - 1) }
}

export async function fetchPlan(
  supabase: AppContext['supabase'], from: string, to: string, scope: CapacityScope, project: string | null, unit: CapacityUnit,
): Promise<{ rows: PlanRow[]; error: string | null }> {
  return fetchCapacityRows<PlanRow>(supabase, 'capacity_plan', { p_from: from, p_to: to, p_scope: scope, p_project: project, p_unit: unit })
}

export async function fetchAllocationBreakdown(
  supabase: AppContext['supabase'], from: string, to: string, scope: CapacityScope, project: string | null,
) {
  return fetchCapacityRows<{ user_id: string; full_name: string; project_id: string | null; code: string; project_name: string; allocated_minutes: number }>(supabase, 'capacity_allocation_breakdown', { p_from: from, p_to: to, p_scope: scope, p_project: project })
}

/** A database error turned into something a non-technical person can act on. */
export function planError(message: string | null): string | null {
  if (!message) return null
  if (/could not find the function|does not exist|PGRST202/i.test(message)) {
    return 'Capacity planning needs database update 0023. Ask whoever manages the database to apply it.'
  }
  if (/Not allowed/i.test(message)) return 'Your role cannot see this capacity plan.'
  if (/shorter range|valid range/i.test(message)) return 'Choose a shorter period.'
  return 'The capacity plan could not be loaded. Refresh to try again.'
}

/** Shared by the filtered view and the exact same CSV export. */
export function capacityViewParams(get: (key: string) => string | null | undefined) {
  const view = get('view') === 'summary' ? 'summary' : 'plan'
  const unit: CapacityUnit = get('unit') === 'month' ? 'month' : 'week'
  const raw = Number(get('span'))
  const span = SPAN_CHOICES[unit].includes(raw) ? raw : unit === 'month' ? 3 : 6
  const o = Number(get('offset'))
  const offset = Number.isInteger(o) && Math.abs(o) <= 52 ? o : 0
  const w = Number(get('weeks'))
  const weeks = (WEEK_CHOICES as readonly number[]).includes(w) ? w : 4
  return { view, unit, span, offset, weeks } as const
}

async function fetchCapacityRows<T>(supabase: AppContext['supabase'], rpc: string, args: Record<string, unknown>): Promise<{rows: T[]; error: string | null}> {
  const rows: T[] = []
  for (let start = 0; ; start += 500) {
    const {data, error} = await supabase.rpc(rpc, args).range(start, start + 499)
    if (error) return {rows: [], error: error.message}
    const page = (data ?? []) as T[]
    rows.push(...page)
    if (page.length < 500) return {rows, error: null}
  }
}

export function capacityAnchor(today: string, requested: unknown) { return isIsoDate(requested) ? requested : today }
export function defaultCapacityScope(scopes: CapacityScope[], project: unknown) { return project && scopes.includes("project") ? "project" : scopes[0] }
