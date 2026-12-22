import { type NextRequest } from 'next/server'
import { csvResponse, hours, textResponse, toCsv } from '@/lib/reports/csv'
import { dbErrorResponse, exportGuard, previousMonth, rangeParam } from '@/lib/reports/exports'
import { LEAVE_TYPES, roleLabel, type LeaveType } from '@/lib/shared/types'

export const dynamic = 'force-dynamic'

/**
 * Payroll summary (HR, CHRO): per person, scheduled hours, approved and pending hours,
 * approved leave days by type, and working days with no submitted timesheet.
 * Default range: last calendar month. public.payroll_export() checks the role again
 * and records the export in the audit log.
 */
export async function GET(req: NextRequest) {
  const g = await exportGuard(['hr', 'chro'])
  if ('res' in g) return g.res
  const { supabase, today } = g.ctx
  const r = rangeParam(req.nextUrl.searchParams, previousMonth(today), 92)
  if ('error' in r) return textResponse(400, r.error)

  const { data, error } = await supabase.rpc('payroll_export', { p_from: r.from, p_to: r.to })
  if (error) return dbErrorResponse(error.message, 'The payroll data could not be read. Try again.')

  type Row = { emp_no: string | null; full_name: string; email: string; department: string | null; team: string | null; job_position: string | null; role: string; tracks_time: boolean; scheduled_minutes: number; approved_minutes: number; pending_minutes: number; leave_days: Record<string, number>; leave_minutes: number; unsubmitted_days: number }
  const rows = ((data ?? []) as Row[]).map((p) => [
    p.emp_no ?? '', p.full_name, p.email, p.department ?? '', p.team ?? '', p.job_position ?? '', roleLabel(p.role), p.tracks_time,
    hours(p.scheduled_minutes), hours(p.approved_minutes), hours(p.pending_minutes),
    ...LEAVE_TYPES.map((t: LeaveType) => Number(p.leave_days?.[t] ?? 0)),
    hours(p.leave_minutes), p.tracks_time ? p.unsubmitted_days : '',
  ])
  const csv = toCsv(
    ['Employee no.', 'Name', 'Email', 'Department', 'Team', 'Position', 'Role', 'Tracks time', 'Scheduled hours', 'Approved hours', 'Hours awaiting approval',
     'Annual leave days', 'Sick leave days', 'Casual leave days', 'Unpaid leave days', 'Compassionate leave days', 'Leave hours', 'Working days not submitted'],
    rows,
  )
  return csvResponse(`payroll_${r.from}_to_${r.to}.csv`, csv)
}
