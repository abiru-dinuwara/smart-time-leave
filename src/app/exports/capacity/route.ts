import { type NextRequest } from 'next/server'
import { UUID_RE } from '@/lib/approval-records'
import { WEEK_CHOICES, fetchCapacity, horizon, scopesFor, type CapacityScope } from '@/lib/capacity'
import { csvResponse, hours, textResponse, toCsv } from '@/lib/csv'
import { dbErrorResponse, exportGuard } from '@/lib/exports'
import { roleLabel } from '@/lib/types'

export const dynamic = 'force-dynamic'

/** The capacity forecast as CSV: one row per person per week. Same scopes as the Capacity page. */
export async function GET(req: NextRequest) {
  const g = await exportGuard()
  if ('res' in g) return g.res
  const { supabase, profile, today } = g.ctx
  const scopes = scopesFor(profile.role)
  if (scopes.length === 0) return textResponse(403, 'Your role has no capacity forecast.')

  const sp = req.nextUrl.searchParams
  const scope = (scopes as string[]).includes(sp.get('scope') ?? '') ? (sp.get('scope') as CapacityScope) : scopes[0]
  const w = Number.parseInt(sp.get('weeks') ?? '', 10)
  const weeks = (WEEK_CHOICES as readonly number[]).includes(w) ? w : 4
  const project = scope === 'project' && UUID_RE.test(sp.get('project') ?? '') ? sp.get('project') : null
  if (scope === 'project' && !project) return textResponse(400, 'Choose a project first.')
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
