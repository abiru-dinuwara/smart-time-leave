import { type NextRequest } from 'next/server'
import { UUID_RE } from '@/lib/reports/approval-records'
import { capacityViewParams, capacityAnchor, defaultCapacityScope, fetchPlan, fetchCapacity, horizon, planWindow, scopesFor, type CapacityScope } from '@/lib/capacity/capacity'
import { csvResponse, hours, textResponse, toCsv } from '@/lib/reports/csv'
import { dbErrorResponse, exportGuard } from '@/lib/reports/exports'
import { cellFromRow, STATE_LABEL, stateOf } from '@/lib/capacity/capacity-plan'
import { roleLabel } from '@/lib/shared/types'

export const dynamic = 'force-dynamic'

/** The capacity forecast as CSV: one row per person per week. Same scopes as the Capacity page. */
export async function GET(req: NextRequest) {
  const g = await exportGuard()
  if ('res' in g) return g.res
  const { supabase, profile, today } = g.ctx
  const scopes = scopesFor(profile.role)
  if (scopes.length === 0) return textResponse(403, 'Your role has no capacity forecast.')

  const sp = req.nextUrl.searchParams
  const requestedScope = sp.get('scope')
  if (requestedScope && !(scopes as string[]).includes(requestedScope)) return textResponse(403, 'Your role cannot download this capacity scope.')
  const scope = requestedScope ? requestedScope as CapacityScope : defaultCapacityScope(scopes,sp.get("project"))
  const {view, unit, span, offset, weeks} = capacityViewParams(k => sp.get(k))
  const project = scope === 'project' && UUID_RE.test(sp.get('project') ?? '') ? sp.get('project') : null
  if (scope === 'project' && !project) return textResponse(400, 'Choose a project first.')
  if (view === 'plan') {
    const { from, to } = planWindow(capacityAnchor(today,sp.get("anchor")), unit, span, offset)
    const res = await fetchPlan(supabase, from, to, scope, project, unit)
    if (res.error) return dbErrorResponse(res.error, 'The plan could not be read. Try again.')
    const rows = res.rows.map(r => {
      const c = cellFromRow(r)
      return [from,to,r.bucket_start,r.full_name,r.department,roleLabel(r.role),hours(c.scheduled),hours(c.leave),hours(c.pending),hours(c.available),hours(c.planned),hours(c.free),hours(c.over),c.allocation === null ? '' : Math.round(c.allocation*100), STATE_LABEL[stateOf(c)]]
    })
    return csvResponse(`capacity_plan_${unit}_${from}_to_${to}.csv`, toCsv(
      ['Range from','Range to','Period starting','Name','Department','Role','Scheduled hours','Approved leave hours','Pending leave hours','Available hours','All project planned hours','Free hours','Overallocated hours','Allocation %','State'], rows))
  }
  const { from, to } = horizon(today, weeks)

  const res = await fetchCapacity(supabase, from, to, scope, project)
  if (res.error) return dbErrorResponse(res.error, 'The forecast could not be read. Try again.')
  const rows = res.rows.map((r) => [
    r.week_start, r.full_name, r.department, roleLabel(r.role),
    hours(r.working_minutes), hours(r.leave_minutes), hours(r.pending_minutes), hours(r.available_minutes),
    r.working_minutes > 0 ? Math.round((r.available_minutes / r.working_minutes) * 100) : '',
  ])
  const csv = toCsv(['Week starting', 'Name', 'Department', 'Role', 'Scheduled hours', 'Approved leave hours', 'Pending leave hours', 'Available hours', 'Available %'], rows)
  return csvResponse(`capacity_${scope}_${from}_to_${to}.csv`, csv)
}
