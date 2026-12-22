import { type NextRequest } from 'next/server'
import { fetchApprovalRecords, parseHistoryFilters } from '@/lib/reports/approval-records'
import { csvResponse, hours, textResponse, toCsv, type Cell } from '@/lib/reports/csv'
import { exportGuard } from '@/lib/reports/exports'
import { APPROVAL_STATUS_LABEL, LEAVE_LABEL, roleLabel } from '@/lib/shared/types'

export const dynamic = 'force-dynamic'

const MAX_ROWS = 5000

/**
 * Approval History as CSV, with the same filters as the page. Scope comes from
 * public.approval_records(): an approver gets their own queue and decisions, HR and
 * the CHRO get the organisation (read only).
 */
export async function GET(req: NextRequest) {
  const g = await exportGuard()
  if ('res' in g) return g.res
  const { supabase, seesApprovalHistory } = g.ctx
  if (!seesApprovalHistory) return textResponse(403, 'Your role cannot download approval history.')

  const f = parseHistoryFilters(Object.fromEntries(req.nextUrl.searchParams))
  const rows: Cell[][] = []
  let total = 0
  for (let offset = 0; offset < MAX_ROWS; offset += 200) {
    const page = await fetchApprovalRecords(supabase, f, { limit: 200, offset })
    if (page.error) return textResponse(500, 'Approval history could not be read. Try again.')
    total = page.total
    for (const r of page.rows) {
      const what = r.kind === 'leave'
        ? `${LEAVE_LABEL[r.leave_type!] ?? r.leave_type} ${r.start_date} to ${r.end_date}${r.half && r.half !== 'none' ? ` (${r.half === 'AM' ? 'morning' : 'afternoon'})` : ''}`
        : `Timesheet ${r.work_date}`
      rows.push([
        r.kind === 'leave' ? 'Leave' : 'Timesheet', r.owner_name, roleLabel(r.owner_role), r.owner_department ?? '', what,
        r.kind === 'leave' ? Number(r.days ?? 0) : '', r.kind === 'timesheet' ? hours(r.total_minutes) : '', r.projects ?? '',
        r.submitted_at?.slice(0, 10) ?? '', APPROVAL_STATUS_LABEL[r.status]?.[0] ?? r.status, r.approver_name ?? '',
        r.decided_at?.slice(0, 10) ?? '', r.decision_note ?? '',
      ])
    }
    if (page.rows.length < 200 || rows.length >= total) break
  }
  const csv = toCsv(
    ['Type', 'Employee', 'Role', 'Department', 'Request', 'Leave days', 'Hours', 'Projects', 'Submitted', 'Status', 'Approver', 'Decided on', 'Comment'],
    rows,
  )
  return csvResponse(`approval-history${f.from ? `_${f.from}` : ''}${f.to ? `_to_${f.to}` : ''}.csv`, csv)
}
