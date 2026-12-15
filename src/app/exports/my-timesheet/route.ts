import { type NextRequest } from 'next/server'
import { csvResponse, hours, textResponse, toCsv } from '@/lib/csv'
import { entryMinutes, hhmm } from '@/lib/dates'
import { exportGuard, monthToDate, rangeParam } from '@/lib/exports'
import { ENTRY_STATUS_LABEL, type EntryStatus } from '@/lib/types'

export const dynamic = 'force-dynamic'

/** My own time entries for a date range (default: this month so far). */
export async function GET(req: NextRequest) {
  const g = await exportGuard()
  if ('res' in g) return g.res
  const { supabase, profile, today, personal } = g.ctx
  if (!personal) return textResponse(403, 'Your role has no personal timesheet.')
  const r = rangeParam(req.nextUrl.searchParams, monthToDate(today), 366)
  if ('error' in r) return textResponse(400, r.error)

  const [entRes, dayRes] = await Promise.all([
    supabase
      .from('time_entries')
      .select('work_date, task, description, start_time, end_time, break_min, status, project:projects(code,name)')
      .eq('user_id', profile.id)
      .gte('work_date', r.from)
      .lte('work_date', r.to)
      .order('work_date')
      .order('start_time')
      .limit(5000),
    supabase
      .from('daily_timesheets')
      .select('work_date, status, reviewed_at, review_note, reviewer:profiles!reviewed_by(full_name)')
      .eq('user_id', profile.id)
      .gte('work_date', r.from)
      .lte('work_date', r.to)
      .limit(400),
  ])
  if (entRes.error || dayRes.error) return textResponse(500, 'The timesheet could not be read. Try again.')

  type Day = { work_date: string; status: EntryStatus; reviewed_at: string | null; review_note: string | null; reviewer: { full_name: string } | { full_name: string }[] | null }
  const days = new Map<string, Day>()
  for (const d of (dayRes.data ?? []) as unknown as Day[]) days.set(d.work_date, d)
  const one = <T,>(v: T | T[] | null) => (Array.isArray(v) ? v[0] ?? null : v)

  type Ent = { work_date: string; task: string; description: string; start_time: string; end_time: string; break_min: number; status: EntryStatus; project: { code: string; name: string } | { code: string; name: string }[] | null }
  const rows = ((entRes.data ?? []) as unknown as Ent[]).map((e) => {
    const p = one(e.project)
    const d = days.get(e.work_date)
    const status = d?.status ?? e.status
    return [
      e.work_date, p?.code ?? '', p?.name ?? '', e.task, e.description, hhmm(e.start_time), hhmm(e.end_time), e.break_min,
      hours(entryMinutes(e)), ENTRY_STATUS_LABEL[status]?.[0] ?? status, one(d?.reviewer ?? null)?.full_name ?? '', d?.review_note ?? '',
    ]
  })
  const csv = toCsv(['Date', 'Project code', 'Project', 'Task', 'Description', 'Start', 'End', 'Break (min)', 'Hours', 'Day status', 'Decided by', 'Approver comment'], rows)
  return csvResponse(`my-timesheet_${r.from}_to_${r.to}.csv`, csv)
}
