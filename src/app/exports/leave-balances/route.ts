import { type NextRequest } from 'next/server'
import { csvResponse, toCsv } from '@/lib/reports/csv'
import { dbErrorResponse, exportGuard, yearParam } from '@/lib/reports/exports'
import { LEAVE_LABEL, roleLabel, type LeaveType } from '@/lib/shared/types'

export const dynamic = 'force-dynamic'

/** Leave balances for every active employee in a year (HR, CHRO). Audited by the database. */
export async function GET(req: NextRequest) {
  const g = await exportGuard(['hr', 'chro'])
  if ('res' in g) return g.res
  const { supabase, today } = g.ctx
  const year = yearParam(req.nextUrl.searchParams, today)

  const { data, error } = await supabase.rpc('leave_balances_export', { p_year: year })
  if (error) return dbErrorResponse(error.message, 'Leave balances could not be read. Try again.')

  type Row = { emp_no: string | null; full_name: string; department: string | null; role: string; leave_type: LeaveType; allocated: number | null; used: number; pending: number; remaining: number | null }
  const rows = ((data ?? []) as Row[]).map((b) => [
    b.emp_no ?? '', b.full_name, b.department ?? '', roleLabel(b.role), LEAVE_LABEL[b.leave_type] ?? b.leave_type,
    b.allocated === null ? 'No limit' : Number(b.allocated), Number(b.used), Number(b.pending), b.remaining === null ? 'No limit' : Number(b.remaining),
  ])
  const csv = toCsv(['Employee no.', 'Name', 'Department', 'Role', 'Leave type', 'Allowance', 'Used', 'Pending', 'Remaining'], rows)
  return csvResponse(`leave-balances_${year}.csv`, csv)
}
