import Link from 'next/link'
import type { AppContext } from '@/lib/auth'
import { Badge, Empty, Stat, Tag } from '@/components/ui'
import { addDays, entryMinutes, fmtDate, fmtMinutes, mondayOf, n1 } from '@/lib/dates'
import { ENTRY_STATUS_LABEL, LEAVE_LABEL, type EntryStatus, type LeaveType } from '@/lib/types'

type Ent = { work_date: string; start_time: string; end_time: string; break_min: number; status: EntryStatus }
type Ltr = { work_date: string; leave_minutes: number; leave_session: 'full' | 'AM' | 'PM'; leave_type: LeaveType }

const sessionLabel = (s: 'full' | 'AM' | 'PM') => (s === 'full' ? 'Full day' : s === 'AM' ? 'Morning' : 'Afternoon')

/**
 * The current working week at a glance: each day's scheduled minutes (from the
 * employee's working schedule), what they logged, any approved leave, the
 * timesheet status, and whether a work/leave conflict is open. Minutes are exact.
 */
export default async function WeekView({ ctx }: { ctx: Pick<AppContext, 'supabase' | 'profile' | 'org' | 'today'> }) {
  const { supabase, profile, today } = ctx
  const weekStart = mondayOf(today)
  const days = Array.from({ length: 7 }, (_, i) => addDays(weekStart, i))
  const weekEnd = days[6]

  const [entRes, sheetRes, ltrRes, confRes, ...sched] = await Promise.all([
    supabase.from('time_entries').select('work_date, start_time, end_time, break_min, status').eq('user_id', profile.id).gte('work_date', weekStart).lte('work_date', weekEnd),
    supabase.from('daily_timesheets').select('work_date, status').eq('user_id', profile.id).gte('work_date', weekStart).lte('work_date', weekEnd),
    supabase.from('leave_time_records').select('work_date, leave_minutes, leave_session, leave_type').eq('user_id', profile.id).eq('status', 'active').gte('work_date', weekStart).lte('work_date', weekEnd),
    supabase.from('time_leave_conflicts').select('work_date').eq('user_id', profile.id).eq('status', 'open').gte('work_date', weekStart).lte('work_date', weekEnd),
    ...days.map((d) => supabase.rpc('employee_working_minutes', { p_user: profile.id, p_date: d })),
  ])
  const ents = (entRes.data ?? []) as Ent[]
  const sheets = new Map(((sheetRes.data ?? []) as { work_date: string; status: EntryStatus }[]).map((s) => [s.work_date, s.status]))
  const ltrs = (ltrRes.data ?? []) as Ltr[]
  const conflicts = new Set(((confRes.data ?? []) as { work_date: string }[]).map((c) => c.work_date))
  const scheduledOf = new Map(days.map((d, i) => [d, Number(sched[i].data ?? 0)]))

  const loggedOf = (d: string) => ents.filter((e) => e.work_date === d).reduce((s, e) => s + entryMinutes(e), 0)
  const leaveOf = (d: string) => ltrs.filter((l) => l.work_date === d)
  const leaveMinOf = (d: string) => leaveOf(d).reduce((s, l) => s + l.leave_minutes, 0)

  const totalScheduled = days.reduce((s, d) => s + (scheduledOf.get(d) ?? 0), 0)
  const totalLogged = days.reduce((s, d) => s + loggedOf(d), 0)
  const totalLeave = days.reduce((s, d) => s + leaveMinOf(d), 0)
  const anyConflict = conflicts.size > 0

  return (
    <>
      <div className="stats">
        <Stat label="Scheduled this week" value={fmtMinutes(totalScheduled)} sub={`${n1(totalScheduled / 60)}h across your working days`} icon="calendar" />
        <Stat label="Logged this week" value={fmtMinutes(totalLogged)} sub={totalScheduled ? `${Math.round((totalLogged / totalScheduled) * 100)}% of scheduled` : '—'} icon="clock" />
        <Stat label="On leave" value={fmtMinutes(totalLeave)} sub="approved absence this week" icon="leave" />
        <Stat label="Conflicts" value={conflicts.size} tone={anyConflict ? 'bad' : undefined} sub={anyConflict ? 'work overlaps approved leave' : 'none'} icon="alert" />
      </div>

      <section className="card flush">
        <div className="ch">
          <h2>Week of {fmtDate(weekStart, { day: 'numeric', month: 'short' })}</h2>
          <span className="muted sm">{fmtMinutes(totalLogged)} logged of {fmtMinutes(totalScheduled)}</span>
        </div>
        <div className="tw">
          <table>
            <thead>
              <tr>
                <th scope="col">Day</th>
                <th scope="col" className="num">Scheduled</th>
                <th scope="col" className="num">Logged</th>
                <th scope="col">Leave</th>
                <th scope="col">Status</th>
                <th scope="col"><span className="sr">Open</span></th>
              </tr>
            </thead>
            <tbody>
              {days.map((d) => {
                const scheduled = scheduledOf.get(d) ?? 0
                const logged = loggedOf(d)
                const lv = leaveOf(d)
                const st = sheets.get(d)
                const isToday = d === today
                const working = scheduled > 0
                const loggable = isToday || (d < today && working)
                return (
                  <tr key={d} className={isToday ? 'is-today' : undefined}>
                    <td className="nowrap"><b>{fmtDate(d, { weekday: 'short', day: 'numeric', month: 'short' })}</b>{isToday && <span className="muted xs"> · today</span>}</td>
                    <td className="num nowrap">{working ? fmtMinutes(scheduled) : <span className="muted">Non-working</span>}</td>
                    <td className="num nowrap">{logged > 0 ? fmtMinutes(logged) : <span className="muted">—</span>}</td>
                    <td className="sm">
                      {lv.length === 0 ? <span className="muted">—</span> : lv.map((l, i) => <div key={i}><Tag>{LEAVE_LABEL[l.leave_type]}</Tag> <span className="muted xs">{sessionLabel(l.leave_session)}</span></div>)}
                    </td>
                    <td>
                      <div className="row tight">
                        {st && st !== 'draft' ? <Badge label={ENTRY_STATUS_LABEL[st][0]} tone={ENTRY_STATUS_LABEL[st][1]} /> : working ? <Badge label={logged > 0 ? 'Draft' : 'Nothing logged'} tone="gray" /> : null}
                        {conflicts.has(d) && <Badge label="Conflict" tone="red" />}
                      </div>
                    </td>
                    <td className="right">
                      {loggable && <Link className="btn s" href={isToday ? '/timesheet' : `/timesheet?date=${d}`}>{isToday ? 'Open today' : 'Open'}</Link>}
                    </td>
                  </tr>
                )
              })}
            </tbody>
          </table>
        </div>
        {anyConflict && (
          <p className="hint-line" style={{ padding: '10px 18px' }}>
            A conflict means you have logged work on a day you also have approved leave. Your approver resolves these — you will be notified of the outcome.
          </p>
        )}
        {totalScheduled === 0 && ents.length === 0 && <Empty title="No working days this week" icon="calendar">Your schedule has no working days in this week.</Empty>}
      </section>
    </>
  )
}
