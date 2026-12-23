import Link from 'next/link'
import type { AppContext, ApprovalCounts } from '@/lib/auth'
import { fetchApprovalRecords } from '@/lib/approval-records'
import { fetchCapacity, summariseWeeks } from '@/lib/capacity'
import ApprovalTable from '@/components/ApprovalTable'
import { TableScroll, Badge, Card, Empty, Person, Stat } from '@/components/ui'
import { addDays, entryMinutes, fmtDate, fmtMinutes, fmtRange, mondayOf } from '@/lib/dates'
import { availabilityState } from '@/lib/team-availability'
import type { TeamAvailabilityRow } from '@/lib/types'
import { ENTRY_STATUS_LABEL, LEAVE_LABEL, rolesApprovedBy, type EntryStatus, type LeaveRequest } from '@/lib/types'

type Report = { id: string; full_name: string; position: string | null; tracks_time: boolean }

/** Manager view: the people assigned to this Manager (Employees, Team Leaders, Project Managers). */
export default async function ManagerSection({ ctx, counts }: { ctx: AppContext; counts: ApprovalCounts }) {
  const { supabase, profile, org, today } = ctx
  const weekStart = mondayOf(today)
  const weekEnd = addDays(weekStart, 6)

  // Only people whose role routes to a Manager (Employee, Team Leader, PM) are really assigned (public._assigned_approver).
  const { data: repData } = await supabase.from('profiles').select('id, full_name, position, tracks_time').eq('manager_id', profile.id).eq('active', true).in('role', rolesApprovedBy('manager')).order('full_name')
  const reports = (repData ?? []) as Report[]
  const ids = reports.map((r) => r.id)

  const nextMon = addDays(weekStart, 7)
  const [leaveRes, entRes, todayRes, recent, targets, availRes, capRes] = await Promise.all([
    ids.length
      ? supabase.from('leave_requests').select('user_id, type, start_date, end_date, status').in('user_id', ids).in('status', ['approved', 'pending']).gte('end_date', today).lte('start_date', addDays(today, 14)).order('start_date')
      : Promise.resolve({ data: [] }),
    ids.length ? supabase.from('time_entries').select('user_id, start_time, end_time, break_min, status').in('user_id', ids).gte('work_date', weekStart).lte('work_date', weekEnd) : Promise.resolve({ data: [] }),
    ids.length ? supabase.from('daily_timesheets').select('user_id, status').in('user_id', ids).eq('work_date', today) : Promise.resolve({ data: [] }),
    fetchApprovalRecords(supabase, { sort: 'decided', dir: 'desc' }, { limit: 8 }),
    ids.length ? Promise.all(ids.map((id) => supabase.rpc('person_days', { p_user: id, p_from: weekStart, p_to: weekEnd }))) : Promise.resolve([]),
    // schedule-aware availability today for the people assigned to me (BUG-DB-01/03)
    ids.length ? supabase.rpc('team_availability', { p_date: today }) : Promise.resolve({ data: [], error: null }),
    // next week's capacity (update 0015); hidden when the database does not have it yet
    ids.length ? fetchCapacity(supabase, nextMon, addDays(nextMon, 6), 'team') : Promise.resolve({ rows: [], error: null }),
  ])
  const nextWeek = capRes.error ? null : summariseWeeks(capRes.rows)[0] ?? null
  const targetsArr = targets as { data: { working_minutes: number; leave_minutes: number }[] | null }[]
  // weekly target = scheduled minutes minus approved leave (BUG-DB-02)
  const weekTargetOf = new Map(ids.map((id, i) => [id, (targetsArr[i]?.data ?? []).reduce((s, d) => s + Math.max(0, d.working_minutes - d.leave_minutes), 0)]))
  const avail = new Map(((availRes.data ?? []) as TeamAvailabilityRow[]).map((a) => [a.user_id, a]))
  // Treat missing availability rows as incomplete data, not as employees being available.
  const availError = Boolean(availRes.error) || reports.some(r => !avail.has(r.id))
  const leaves = (leaveRes.data ?? []) as Pick<LeaveRequest, 'user_id' | 'type' | 'start_date' | 'end_date' | 'status'>[]
  const ents = (entRes.data ?? []) as { user_id: string; start_time: string; end_time: string; break_min: number; status: EntryStatus }[]
  const todaySheets = new Map(((todayRes.data ?? []) as { user_id: string; status: EntryStatus }[]).map((s) => [s.user_id, s.status]))
  const decisions = recent.rows.filter((r) => r.decided_at && r.approver_id === profile.id).slice(0, 5)

  const state = (id: string) => availabilityState(avail.get(id))
  const awayToday = (id: string) => state(id) === 'away'
  const partToday = (id: string) => state(id) === 'partial'
  const away = reports.filter(r => awayToday(r.id))
  const partial = reports.filter(r => partToday(r.id))
  const available = reports.filter(r => ['available','partial'].includes(state(r.id)))
  const nonWorking = reports.filter(r => state(r.id) === 'nonworking')
  const upcoming = leaves.filter((l) => l.start_date > today)
  const name = new Map(reports.map((r) => [r.id, r.full_name]))
  const minsFor = (id: string) => ents.filter((e) => e.user_id === id).reduce((s, e) => s + entryMinutes(e), 0)
  // Only approved entries count toward confirmed effort; logged effort also includes unreviewed time.
  const approvedFor = (id: string) => ents.filter((e) => e.user_id === id && e.status === 'approved').reduce((s, e) => s + entryMinutes(e), 0)
  const trackers = reports.filter((r) => r.tracks_time)
  // expected today = people who track time, are scheduled to work today and are not on full-day leave (BUG-DB-03)
  const expectedToday = trackers.filter((r) => (avail.get(r.id)?.working_minutes ?? 0) > 0 && !awayToday(r.id))
  const submittedToday = expectedToday.filter((r) => ['submitted', 'approved'].includes(todaySheets.get(r.id) ?? '')).length

  return (
    <section className="dashboard-section" aria-labelledby="my-team">
      <h2 className="section-h" id="my-team">My team</h2>
      <div className="stats">
        <Stat label="Assigned people" value={reports.length} sub={availError ? 'Availability could not be loaded' : `${available.length} available today${partial.length ? ` · ${partial.length} partial` : ''}${nonWorking.length ? ` · ${nonWorking.length} not scheduled` : ''}`} icon="users" href="/team" />
        <Stat label="Leave to approve" value={counts.leave} tone={counts.leave ? 'warn' : undefined} sub="from your Employees, Team Leaders and PMs" icon="leave" href="/approvals" />
        <Stat label="Timesheets to approve" value={counts.timesheets} tone={counts.timesheets ? 'warn' : undefined} sub="daily timesheets" icon="clock" href="/approvals?tab=timesheets" />
        <Stat label="Cancellations & conflicts" value={counts.cancellations + counts.conflicts} tone={counts.cancellations + counts.conflicts ? 'warn' : undefined} sub="waiting for your decision" icon="alert" href={counts.cancellations || !counts.conflicts ? '/approvals?tab=cancellations' : '/approvals?tab=conflicts'} />
        <Stat label="Submitted today" value={availError ? '—' : `${submittedToday}/${expectedToday.length}`} sub="of the people scheduled to work today" icon="check" />
        {nextWeek && nextWeek.working > 0 && (
          <Stat label="Capacity next week" value={`${Math.round(nextWeek.ratio * 100)}%`} tone={nextWeek.ratio < 0.7 ? 'bad' : nextWeek.ratio < 0.85 ? 'warn' : undefined} sub={`${Math.round(nextWeek.available / 60)} of ${Math.round(nextWeek.working / 60)} h available${nextWeek.pending ? ' · pending leave too' : ''}`} icon="trend" href="/capacity" />
        )}
      </div>

      <div className="grid g2">
        <Card title="Team time this week" flush action={<span className="muted sm">logged vs each person&apos;s schedule</span>}>
          {trackers.length === 0 ? (
            <Empty title="No one on your team tracks time" icon="clock" />
          ) : (
            <TableScroll label="Team time this week">
              <table className="compact">
                <thead>
                  <tr><th scope="col">Employee</th><th scope="col">Today</th><th scope="col" className="num">Logged</th><th scope="col" className="num">Target</th><th scope="col" className="num">Approved</th></tr>
                </thead>
                <tbody>
                  {trackers.map((r) => {
                    const st = todaySheets.get(r.id)
                    const a = awayToday(r.id)
                    return (
                      <tr key={r.id}>
                        <td><Person name={r.full_name} sub={r.position ?? undefined} /></td>
                        <td>{state(r.id) === "unknown" ? <Badge label="Unavailable" tone="gray" /> : state(r.id) === "nonworking" ? <Badge label={avail.get(r.id)?.holiday ? "Holiday" : "Not scheduled"} tone="gray"/> : a ? <Badge label="On leave" tone="blue" /> : partToday(r.id) && !(st && st !== 'draft') ? <Badge label="Half-day leave" tone="blue" /> : st && st !== 'draft' ? <Badge label={ENTRY_STATUS_LABEL[st][0]} tone={ENTRY_STATUS_LABEL[st][1]} /> : <Badge label="Not submitted" tone="gray" />}</td>
                        <td className="num">{fmtMinutes(minsFor(r.id))}</td>
                        <td className="num muted">{fmtMinutes(weekTargetOf.get(r.id) ?? 0)}</td>
                        <td className="num">{fmtMinutes(approvedFor(r.id))}</td>
                      </tr>
                    )
                  })}
                </tbody>
              </table>
            </TableScroll>
          )}
        </Card>

        <Card title="Team availability" action={<Link className="btn s ghost" href="/team">Details</Link>}>
          <div className="lab">Away today ({away.length}){partial.length ? ` · half day (${partial.length})` : ''}</div>
          {availError ? (
            <p className="muted sm" style={{ margin: '4px 0 12px' }}>Availability could not be loaded — refresh to try again.</p>
          ) : away.length + partial.length === 0 ? (
            <p className="muted sm" style={{ margin: '4px 0 12px' }}>{available.length ? "Everyone scheduled today is available." : "Nobody is scheduled to work today."}</p>
          ) : (
            <ul className="list" style={{ marginBottom: 12 }}>
              {[...away, ...partial].map((r) => {
                const l = leaves.find((x) => x.user_id === r.id && x.status === 'approved' && x.start_date <= today && today <= x.end_date)
                const a = avail.get(r.id)
                const when = a?.full_leave ? 'Full day' : a?.am_leave ? 'Morning' : 'Afternoon'
                return (
                  <li className="li" key={r.id}>
                    <Person name={r.full_name} sub={`${when}${l ? ` · ${LEAVE_LABEL[l.type]} · back after ${fmtDate(l.end_date)}` : ''}`} />
                  </li>
                )
              })}
            </ul>
          )}
          <div className="lab">Next 14 days</div>
          {upcoming.length === 0 ? (
            <p className="muted sm" style={{ marginTop: 4 }}>No upcoming leave.</p>
          ) : (
            <ul className="list">
              {upcoming.slice(0, 6).map((l, i) => (
                <li className="li" key={i}>
                  <div className="grow">
                    <div className="t sm">{name.get(l.user_id)}</div>
                    <div className="muted xs">{LEAVE_LABEL[l.type]} · {fmtRange(l.start_date, l.end_date)}</div>
                  </div>
                  <Badge label={l.status === 'approved' ? 'Approved' : 'Pending'} tone={l.status === 'approved' ? 'green' : 'amber'} />
                </li>
              ))}
            </ul>
          )}
        </Card>
      </div>

      <Card title="My recent approval decisions" flush className="mt" action={<Link className="btn s ghost" href="/approvals/history">Full history</Link>}>
        {decisions.length === 0 ? <Empty title="No decisions yet" icon="history" /> : <ApprovalTable rows={decisions} tz={org.timezone} compact />}
      </Card>
    </section>
  )
}
