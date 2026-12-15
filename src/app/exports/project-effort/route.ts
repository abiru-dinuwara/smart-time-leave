import { type NextRequest } from 'next/server'
import { csvResponse, hours, textResponse, toCsv } from '@/lib/csv'
import { dbErrorResponse, exportGuard, monthToDate, rangeParam } from '@/lib/exports'

export const dynamic = 'force-dynamic'

/**
 * Planned vs actual effort per project and person (PM: own projects; HR, CHRO, CEO: all).
 * Default range: this month so far.
 */
export async function GET(req: NextRequest) {
  const g = await exportGuard(['pm', 'hr', 'chro', 'ceo'])
  if ('res' in g) return g.res
  const { supabase, today } = g.ctx
  const r = rangeParam(req.nextUrl.searchParams, monthToDate(today), 400)
  if ('error' in r) return textResponse(400, r.error)

  const { data, error } = await supabase.rpc('project_effort_export', { p_from: r.from, p_to: r.to })
  if (error) return dbErrorResponse(error.message, 'Project effort could not be read. Try again.')

  type Row = { code: string; project_name: string; project_status: string; pm_name: string; start_date: string | null; deadline: string | null; planned_hours: number; prior_hours: number; employee_name: string; department: string | null; approved_minutes: number; pending_minutes: number; draft_minutes: number }
  const rows = ((data ?? []) as Row[]).map((p) => [
    p.code, p.project_name, p.project_status === 'active' ? 'Active' : 'Archived', p.pm_name, p.start_date ?? '', p.deadline ?? '',
    Number(p.planned_hours), Number(p.prior_hours), p.employee_name, p.department ?? '',
    hours(p.approved_minutes), hours(p.pending_minutes), hours(p.draft_minutes),
  ])
  const csv = toCsv(
    ['Project code', 'Project', 'Status', 'Project manager', 'Start date', 'Deadline', 'Planned hours (project)', 'Hours before the app (project)',
     'Employee', 'Department', 'Approved hours', 'Hours awaiting approval', 'Hours not yet submitted'],
    rows,
  )
  return csvResponse(`project-effort_${r.from}_to_${r.to}.csv`, csv)
}
