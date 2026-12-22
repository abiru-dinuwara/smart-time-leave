import { type NextRequest } from 'next/server'
import { textResponse } from '@/lib/reports/csv'
import { exportGuard } from '@/lib/reports/exports'
import { UUID_RE } from '@/lib/reports/approval-records'
import { icsFile, leaveEventTitle } from '@/lib/calendar/events'
import { LEAVE_LABEL, type LeaveType } from '@/lib/shared/types'

export const dynamic = 'force-dynamic'

/** One of my own approved (or pending) leave requests as a calendar file (.ics) to add to any calendar. */
export async function GET(req: NextRequest) {
  const g = await exportGuard()
  if ('res' in g) return g.res
  const { supabase, profile } = g.ctx
  const id = req.nextUrl.searchParams.get('id') ?? ''
  if (!UUID_RE.test(id)) return textResponse(400, 'Choose a leave request.')

  const { data } = await supabase.from('leave_requests').select('id, type, start_date, end_date, half, status')
    .eq('id', id).eq('user_id', profile.id).in('status', ['approved', 'pending']).maybeSingle()
  const r = data as { id: string; type: LeaveType; start_date: string; end_date: string; half: 'none' | 'AM' | 'PM'; status: string } | null
  if (!r) return textResponse(404, 'That leave request was not found, or it is not approved or pending.')

  const pending = r.status === 'pending'
  const ics = icsFile('My leave', [{ uid: r.id, title: leaveEventTitle(LEAVE_LABEL[r.type], r.half, pending), start: r.start_date, end: r.end_date, tentative: pending }])
  return new Response(ics, {
    headers: { 'Content-Type': 'text/calendar; charset=utf-8', 'Content-Disposition': `attachment; filename="leave_${r.start_date}.ics"`, 'Cache-Control': 'no-store' },
  })
}
