import { type NextRequest } from 'next/server'
import { csvResponse, textResponse, toCsv } from '@/lib/reports/csv'
import { dbErrorResponse, exportGuard, monthToDate, rangeParam } from '@/lib/reports/exports'

import { fetchProjectEffort } from '@/lib/capacity/project-effort'
import { reportById, reportRows, type Row } from '@/lib/reports/reports'

export const dynamic = 'force-dynamic'

/**
 * Planned vs actual effort per project and person (PM: own projects; HR, CHRO, CEO: all).
 * Default range: this month so far.
 */
export async function GET(req: NextRequest) {
  const g = await exportGuard(['pm', 'hr', 'chro'])
  if ('res' in g) return g.res
  const { supabase, today } = g.ctx
  const r = rangeParam(req.nextUrl.searchParams, monthToDate(today), 400)
  if ('error' in r) return textResponse(400, r.error)

  const res = await fetchProjectEffort(supabase, r.from, r.to)
  if (res.error) return dbErrorResponse(res.error, 'Project effort could not be read. Try again.')
  const def = reportById('project_effort')!
  const rows = reportRows(def, res.rows as unknown as Row[])
  return csvResponse(`project-effort_${r.from}_to_${r.to}.csv`, toCsv(def.columns.map(c => c.label), rows))
}
