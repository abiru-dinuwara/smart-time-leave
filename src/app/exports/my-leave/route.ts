import { type NextRequest } from 'next/server'
import { csvResponse, textResponse, toCsv } from '@/lib/csv'
import { exportGuard, yearParam } from '@/lib/exports'
import { LEAVE_LABEL, LEAVE_STATUS_LABEL, type LeaveStatus, type LeaveType } from '@/lib/types'

export const dynamic = 'force-dynamic'

/** My own leave requests overlapping a calendar year (default: this year). */
export async function GET(req: NextRequest) {
  const g = await exportGuard()
  if ('res' in g) return g.res
  const { supabase, profile, today, personal } = g.ctx
  if (!personal) return textResponse(403, 'Your role has no personal leave.')
  const year = yearParam(req.nextUrl.searchParams, today)

  const { data, error } = await supabase
    .from('leave_requests')
    .select('type, start_date, end_date, half, days, reason, status, submitted_at, decided_at, decision_note, decider:profiles!decided_by(full_name)')
    .eq('user_id', profile.id)
    .lte('start_date', `${year}-12-31`)
    .gte('end_date', `${year}-01-01`)
    .order('start_date')
    .limit(2000)
  if (error) return textResponse(500, 'Your leave could not be read. Try again.')

  type Row = { type: LeaveType; start_date: string; end_date: string; half: string; days: number; reason: string | null; status: LeaveStatus; submitted_at: string | null; decided_at: string | null; decision_note: string | null; decider: { full_name: string } | { full_name: string }[] | null }
  const rows = ((data ?? []) as unknown as Row[]).map((l) => {
    const dec = Array.isArray(l.decider) ? l.decider[0] : l.decider
    return [
      LEAVE_LABEL[l.type] ?? l.type, l.start_date, l.end_date, l.half === 'AM' ? 'Morning' : l.half === 'PM' ? 'Afternoon' : 'Full day',
      Number(l.days), LEAVE_STATUS_LABEL[l.status]?.[0] ?? l.status, l.reason ?? '', l.submitted_at?.slice(0, 10) ?? '',
      dec?.full_name ?? '', l.decided_at?.slice(0, 10) ?? '', l.decision_note ?? '',
    ]
  })
  const csv = toCsv(['Leave type', 'First day', 'Last day', 'Session', 'Working days', 'Status', 'Reason', 'Submitted', 'Decided by', 'Decided on', 'Approver comment'], rows)
  return csvResponse(`my-leave_${year}.csv`, csv)
}
