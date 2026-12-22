// The leadership utilisation view (update 0023): reading public.utilisation_overview() and turning
// it into the few numbers a leader actually needs. Every figure here is a TOTAL — no names, no leave
// reasons, no calendar or Jira detail ever reaches this page.
import type { AppContext } from '@/lib/access/auth'
import { addDays } from '@/lib/shared/dates'
import { effortVariance, utilisation, utilisationBand, type UtilisationBand } from '@/lib/capacity/capacity-plan'

export interface DeptRow {
  department: string
  people: number
  scheduled: number
  available: number
  worked: number
  planned: number
  leave: number
}

export interface TrendRow {
  bucket: string
  scheduled: number
  available: number
  planned: number
  worked: number
}

export interface Overview {
  from: string
  to: string
  unit: 'week' | 'month'
  today: string
  active_employees: number
  scheduled_minutes: number
  leave_minutes: number
  available_minutes: number
  worked_minutes: number
  planned_minutes: number
  overallocated_people: number
  overallocated_minutes: number
  people_without_plan: number
  by_department: DeptRow[]
  trend: TrendRow[]
  upcoming_leave: { people?: number; minutes?: number; days?: number }
  pending_leave_minutes: number
  timesheets_waiting: number
}

export type Period = 'month' | 'quarter' | 'ytd' | 'last_month'

export const PERIOD_LABEL: Record<Period, string> = {
  month: 'This month', last_month: 'Last month', quarter: 'Last 3 months', ytd: 'This year',
}

/** The window a period covers, always ending today or at the end of last month. */
export function periodRange(period: Period, today: string): { from: string; to: string; unit: 'week' | 'month' } {
  const firstThis = `${today.slice(0, 7)}-01`
  switch (period) {
    case 'last_month': {
      const to = addDays(firstThis, -1)
      return { from: `${to.slice(0, 7)}-01`, to, unit: 'week' }
    }
    case 'quarter': {
      const month = new Date(`${firstThis}T00:00:00Z`)
      month.setUTCMonth(month.getUTCMonth() - 2)
      const from = month.toISOString().slice(0, 10)
      return { from, to: today, unit: 'month' }
    }
    case 'ytd':
      return { from: `${today.slice(0, 4)}-01-01`, to: today, unit: 'month' }
    default:
      return { from: firstThis, to: today, unit: 'week' }
  }
}

export async function fetchOverview(
  supabase: AppContext['supabase'], from: string, to: string, unit: 'week' | 'month',
): Promise<{ data: Overview | null; error: string | null }> {
  const res = await supabase.rpc('utilisation_overview', { p_from: from, p_to: to, p_unit: unit })
  if (res.error) {
    const m = res.error.message
    if (/could not find the function|does not exist|PGRST202/i.test(m)) {
      return { data: null, error: 'The utilisation dashboard needs database update 0023. Ask whoever manages the database to apply it.' }
    }
    if (/Only HR and leadership|Not allowed/i.test(m)) return { data: null, error: 'Your role cannot see the utilisation dashboard.' }
    return { data: null, error: 'The dashboard could not be loaded. Refresh to try again.' }
  }
  return { data: res.data as Overview, error: null }
}

export interface Kpis {
  utilisation: number | null
  band: UtilisationBand
  plannedUse: number | null
  variance: { minutes: number; ratio: number | null }
  leaveShare: number | null
}

/** The derived figures, all from the shared formulas so they match the capacity matrix exactly. */
export function kpisOf(o: Overview): Kpis {
  const u = utilisation(o.worked_minutes, o.available_minutes)
  return {
    utilisation: u,
    band: utilisationBand(u),
    plannedUse: o.available_minutes > 0 ? o.planned_minutes / o.available_minutes : null,
    variance: effortVariance(o.planned_minutes, o.worked_minutes),
    leaveShare: o.scheduled_minutes > 0 ? o.leave_minutes / o.scheduled_minutes : null,
  }
}

/** Departments sorted by how much of their available time was actually worked. */
export function departmentRows(o: Overview): (DeptRow & { ratio: number | null; band: UtilisationBand })[] {
  return o.by_department
    .map((d) => {
      const r = utilisation(d.worked, d.available)
      return { ...d, ratio: r, band: utilisationBand(r) }
    })
    .sort((a, b) => (b.ratio ?? -1) - (a.ratio ?? -1) || a.department.localeCompare(b.department))
}

/** Past buckets show what was worked; buckets that have not finished are marked as still open. */
export function trendRows(o: Overview): (TrendRow & { ratio: number | null; future: boolean })[] {
  return o.trend.map((t) => ({
    ...t,
    ratio: utilisation(t.worked, t.available),
    future: t.bucket > o.today,
  }))
}
