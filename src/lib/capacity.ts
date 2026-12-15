// Capacity forecast: scheduled time minus approved leave, per person per ISO week,
// from public.capacity_forecast() (update 0015). The database decides who is visible:
//   team    — an approver's validly assigned people (Manager, CHRO, CEO)
//   org     — everyone with a personal workflow (HR, CHRO, CEO)
//   project — a project's active team and its PM (that PM; HR, CHRO, CEO)
// Pending leave is shown separately: it may still be rejected, so it is a risk, not a loss.

import type { AppContext } from '@/lib/auth'
import { addDays, mondayOf } from '@/lib/dates'
import type { AppRole } from '@/lib/types'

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
  switch (role) {
    case 'manager': return ['team']
    case 'chro':
    case 'ceo': return ['team', 'org', 'project']
    case 'hr': return ['org', 'project']
    case 'pm': return ['project']
    default: return []
  }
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
  const { data, error } = await supabase.rpc('capacity_forecast', { p_from: from, p_to: to, p_scope: scope, p_project: project ?? null })
  if (error) return { rows: [], error: error.message }
  return { rows: (data ?? []) as CapacityRow[], error: null }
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
