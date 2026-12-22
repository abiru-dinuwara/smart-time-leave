import Link from 'next/link'
import type { AppContext } from '@/lib/access/auth'
import { TableScroll, Badge, Empty, Notice, Stat, Tag } from '@/components/ui'
import { addDays, entryMinutes, fmtDate, fmtMinutes, isIsoDate, mondayOf, n1 } from '@/lib/shared/dates'
import { ENTRY_STATUS_LABEL, LEAVE_LABEL, type EntryStatus, type LeaveType } from '@/lib/shared/types'

type Ent = { work_date: string; start_time: string; end_time: string; break_min: number; status: EntryStatus }
type Ltr = { work_date: string; leave_minutes: number; leave_session: 'full' | 'AM' | 'PM'; leave_type: LeaveType }

const sessionLabel = (s: 'full' | 'AM' | 'PM') => (s === 'full' ? 'Full day' : s === 'AM' ? 'Morning' : 'Afternoon')

type Day = { work_date: string; working_minutes: number; leave_minutes: number; holiday: string | null; non_working: boolean; full_leave: boolean }

/**
 * One working week at a glance (any week: ?tab=week&week=YYYY-MM-DD, BUG-TS-11):
 * each day's scheduled minutes (from the employee's schedule on THAT date), what
 * they logged, approved leave, the timesheet status and open conflicts. A day only
 * offers "Open" when it can actually be edited (BUG-TS-13); other days with records
 * offer a read-only "View". Leave days say "On leave", not "Nothing logged" (BUG-TS-12).
 */
export default async function WeekView({ ctx, week }: { ctx: Pick<AppContext, 'supabase' | 'profile' | 'org' | 'today'>; week?: string }) {
  const { supabase, profile, today } = ctx
  const thisWeek = mondayOf(today)
  const requested = week && isIsoDate(week) ? mondayOf(week) : thisWeek
  // STLA-073 (update 0012): any past week and up to a year ahead can be VIEWED (e.g. to see
  // approved leave). Future days stay read-only: nothing below offers "Open" for them, and
  // the database still enforces the timesheet editing window. Outside that range the
  // current week is shown with a message instead of silently jumping back.
  const lastWeek = addDays(thisWeek, 7 * 52)
  const outOfRange = requested > lastWeek
  const weekStart = outOfRange ? thisWeek : requested
  const days = Array.from({ length: 7 }, (_, i) => addDays(weekStart, i))
  const weekEnd = days[6]
  const pastDays = days.filter((d) => d < today)

  const [entRes, sheetRes, ltrRes, confRes, dayRes, ...openRes] = await Promise.all([
    supabase.from('time_entries').select('work_date, start_time, end_time, break_min, status').eq('user_id', profile.id).gte('work_date', weekStart).lte('work_date', weekEnd),
    supabase.from('daily_timesheets').select('work_date, status').eq('user_id', profile.id).gte('work_date', weekStart).lte('work_date', weekEnd),
    supabase.from('leave_time_records').select('work_date, leave_minutes, leave_session, leave_type').eq('user_id', profile.id).eq('status', 'active').gte('work_date', weekStart).lte('work_date', weekEnd),
    supabase.from('time_leave_conflicts').select('work_date').eq('user_id', profile.id).eq('status', 'open').gte('work_date', weekStart).lte('work_date', weekEnd),
    supabase.rpc('person_days', { p_user: profile.id, p_from: weekStart, p_to: weekEnd }),
    ...pastDays.map((d) => supabase.rpc('timesheet_date_open', { p_user: profile.id, p_date: d })),
  ])
  const loadFailed = [entRes, sheetRes, ltrRes, confRes, dayRes, ...openRes].some((r) => r.error)
  const openOf = new Map(pastDays.map((d, i) => [d, Boolean(openRes[i].data)]))
  const dayInfo = new Map(((dayRes.data ?? []) as Day[]).map((x) => [x.work_date, x]))
  const ents = (entRes.data ?? []) as Ent[]
  const sheets = new Map(((sheetRes.data ?? []) as { work_date: string; status: EntryStatus }[]).map((s) => [s.work_date, s.status]))
  const ltrs = (ltrRes.data ?? []) as Ltr[]
  const conflicts = new Set(((confRes.data ?? []) as { work_date: string }[]).map((c) => c.work_date))
  const scheduledOf = new Map(days.map((d) => [d, Number(dayInfo.get(d)?.working_minutes ?? 0)]))

  const loggedOf = (d: string) => ents.filter((e) => e.work_date === d).reduce((s, e) => s + entryMinutes(e), 0)
  const leaveOf = (d: string) => ltrs.filter((l) => l.work_date === d)
  const leaveMinOf = (d: string) => leaveOf(d).reduce((s, l) => s + l.leave_minutes, 0)

  const totalScheduled = days.reduce((s, d) => s + (scheduledOf.get(d) ?? 0), 0)
  const totalLogged = days.reduce((s, d) => s + loggedOf(d), 0)
  const totalLeave = days.reduce((s, d) => s + leaveMinOf(d), 0)
  const anyConflict = conflicts.size > 0

  const isThisWeek = weekStart === thisWeek
  return (
    <>
      <nav className="row" aria-label="Choose a week" style={{ marginBottom: 12 }}>
        <Link className="btn s" href={`/timesheet?tab=week&week=${addDays(weekStart, -7)}`}>← Previous week</Link>
        {!isThisWeek && <Link className="btn s" href="/timesheet?tab=week">This week</Link>}
        {weekStart < lastWeek && <Link className="btn s" href={`/timesheet?tab=week&week=${addDays(weekStart, 7)}`}>Next week →</Link>}
        <form action="/timesheet" method="get" className="row tight">
          <input type="hidden" name="tab" value="week" />
          <label className="sr" htmlFor="week-jump">Go to the week containing a date</label>
          <input id="week-jump" type="date" name="week" defaultValue={weekStart} max={addDays(lastWeek, 6)} />
          <button type="submit" className="btn s ghost">Go to week</button>
        </form>
      </nav>
      {outOfRange && <Notice kind="info">That week is more than a year ahead, so this week is shown instead.</Notice>}
      {weekStart > thisWeek && <p className="hint-line" style={{ marginBottom: 12 }}>Future days are shown for planning only — time can be logged on the day itself.</p>}
      {loadFailed && <Notice kind="bad">Some of this week could not be loaded. The figures below may be incomplete — refresh to try again.</Notice>}
      <div className="stats">
        <Stat label="Scheduled" value={fmtMinutes(totalScheduled)} sub={`${n1(totalScheduled / 60)}h across your working days`} icon="calendar" />
        <Stat label="Logged" value={fmtMinutes(totalLogged)} sub={totalScheduled - totalLeave > 0 ? `${Math.round((totalLogged / (totalScheduled - totalLeave)) * 100)}% of scheduled time not on leave` : '—'} icon="clock" />
        <Stat label="On leave" value={fmtMinutes(totalLeave)} sub="approved absence in this week" icon="leave" />
        <Stat label="Conflicts" value={conflicts.size} tone={anyConflict ? 'bad' : undefined} sub={anyConflict ? 'work overlaps approved leave' : 'none'} icon="alert" />
      </div>

      <section className="card flush">
        <div className="ch">
          <h2>{fmtDate(weekStart, { weekday: 'short', day: 'numeric', month: 'short' })} – {fmtDate(weekEnd, { weekday: 'short', day: 'numeric', month: 'short', year: 'numeric' })}</h2>
          <span className="muted sm">{fmtMinutes(totalLogged)} logged of {fmtMinutes(totalScheduled)}</span>
        </div>
        <TableScroll label="Weekly time entries">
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
                const info = dayInfo.get(d)
                const working = scheduled > 0
                const fullLeave = Boolean(info?.full_leave)
                // "Open" only where editing is really possible: today, a day sent back for
                // changes, or an earlier day still inside the back-dating window (database answer).
                const href = st === 'changes' ? `/timesheet?correct=${d}` : isToday ? '/timesheet' : `/timesheet?date=${d}`
                const canOpen = isToday || st === 'changes' || (d < today && openOf.get(d) === true && (!st || st === 'draft'))
                const canView = !canOpen && d < today && (Boolean(st) || logged > 0)
                return (
                  <tr key={d} className={isToday ? 'is-today' : undefined}>
                    <td className="nowrap"><b>{fmtDate(d, { weekday: 'short', day: 'numeric', month: 'short' })}</b>{isToday && <span className="muted xs"> · today</span>}</td>
                    <td className="num nowrap">{working ? fmtMinutes(scheduled) : <span className="muted">{info?.holiday ? `Holiday — ${info.holiday}` : 'Non-working'}</span>}</td>
                    <td className="num nowrap">{logged > 0 ? fmtMinutes(logged) : <span className="muted">—</span>}</td>
                    <td className="sm">
                      {lv.length === 0 ? <span className="muted">—</span> : lv.map((l, i) => <div key={i}><Tag>{LEAVE_LABEL[l.leave_type]}</Tag> <span className="muted xs">{sessionLabel(l.leave_session)}</span></div>)}
                    </td>
                    <td>
                      <div className="row tight">
                        {st && st !== 'draft'
                          ? <Badge label={ENTRY_STATUS_LABEL[st][0]} tone={ENTRY_STATUS_LABEL[st][1]} />
                          : logged > 0
                            ? <Badge label={d < today && !canOpen ? 'Not submitted (closed)' : 'Draft'} tone="gray" />
                            : fullLeave
                              ? <Badge label="On leave" tone="blue" />
                              : working
                                ? <Badge label={d > today ? 'Upcoming' : d < today && !canOpen ? 'Nothing logged (closed)' : 'Nothing logged'} tone="gray" />
                                : null}
                        {conflicts.has(d) && <Badge label="Conflict" tone="red" />}
                      </div>
                    </td>
                    <td className="right">
                      {canOpen && <Link className="btn s" href={href}>{isToday ? 'Open today' : st === 'changes' ? 'Correct' : 'Open'}</Link>}
                      {canView && <Link className="btn s ghost" href={href}>View</Link>}
                    </td>
                  </tr>
                )
              })}
            </tbody>
          </table>
        </TableScroll>
        {anyConflict && (
          <p className="hint-line" style={{ padding: '10px 18px' }}>
            A conflict means you have logged work on a day you also have approved leave. Your approver resolves these — you will be notified of the outcome.
          </p>
        )}
        {!loadFailed && totalScheduled === 0 && ents.length === 0 && <Empty title="No working days this week" icon="calendar">Your schedule has no working days in this week.</Empty>}
      </section>
    </>
  )
}
