import Link from 'next/link'
import type { AppContext, ApprovalCounts } from '@/lib/auth'
import { fetchApprovalRecords } from '@/lib/approval-records'
import ApprovalTable from '@/components/ApprovalTable'
import { Badge, Card, Empty, Person, Stat } from '@/components/ui'
import { addDays, entryMinutes, fmtDate, fmtMinutes, fmtRange, mondayOf } from '@/lib/dates'
import { ENTRY_STATUS_LABEL, LEAVE_LABEL, type EntryStatus, type TeamAvailabilityRow, type LeaveRequest } from '@/lib/types'

type Report = { id: string; full_name: string; position: string | null; tracks_time: boolean }

/** Manager view: the people assigned to this Manager (Employees, Team Leaders, Project Managers). */
export default async function ManagerSection({ ctx, counts }: { ctx: AppContext; counts: ApprovalCounts }) {
  const { supabase, profile, org, today } = ctx
  const weekStart = mondayOf(today)
  const weekEnd = addDays(weekStart, 6)

  const { data: repData, error: repError } = await supabase.from('profiles').select('id, full_name, position, tracks_time').eq('manager_id', profile.id).eq('active', true).order('full_name')
  if (repError) throw new Error('Assigned people could not be loaded.')
  const reports = (repData ?? []) as Report[]
  const ids = reports.map((r) => r.id)

  const [leaveRes, entRes, todayRes, recent, targets, availabilityRes] = await Promise.all([
    ids.length
      ? supabase.from('leave_requests').select('user_id, type, start_date, end_date, status').in('user_id', ids).in('status', ['approved', 'pending']).gte('end_date', today).lte('start_date', addDays(today, 14)).order('start_date')
      : Promise.resolve({ data: [] }),
    ids.length ? supabase.from('time_entries').select('user_id, start_time, end_time, break_min, status').in('user_id', ids).gte('work_date', weekStart).lte('work_date', weekEnd) : Promise.resolve({ data: [] }),
    ids.length ? supabase.from('daily_timesheets').select('user_id, status').in('user_id', ids).eq('work_date', today) : Promise.resolve({ data: [] }),
    fetchApprovalRecords(supabase, { sort: 'decided', dir: 'desc' }, { limit: 8 }),
    ids.length ? Promise.all(ids.map((id) => supabase.rpc('week_work_capacity', { p_user: id, p_start: weekStart, p_end: weekEnd }))) : Promise.resolve([]),
    supabase.rpc('team_availability', { p_date: today }),
  ])
  if ([leaveRes, entRes, todayRes, availabilityRes, ...targets].some((r) => 'error' in r && r.error) || recent.error) {
    throw new Error('Team dashboard data could not be loaded.')
  }
  const capacity = new Map(ids.map((id, i) => [id, targets[i]?.data?.[0] as { scheduled: number; available: number; leave_minutes: number } | undefined]))
  const availability = new Map(((availabilityRes.data ?? []) as TeamAvailabilityRow[]).map((r) => [r.user_id, r]))
  const leaves = (leaveRes.data ?? []) as Pick<LeaveRequest, 'user_id' | 'type' | 'start_date' | 'end_date' | 'status'>[]
  const ents = (entRes.data ?? []) as { user_id: string; start_time: string; end_time: string; break_min: number; status: EntryStatus }[]
  const todaySheets = new Map(((todayRes.data ?? []) as { user_id: string; status: EntryStatus }[]).map((s) => [s.user_id, s.status]))
  const decisions = recent.rows.filter((r) => r.decided_at && r.approver_id === profile.id).slice(0, 5)

  const awayToday = (id: string) => leaves.find((l) => l.user_id === id && l.status === 'approved' && l.start_date <= today && today <= l.end_date)
  const away = reports.filter((r) => {
    const a = availability.get(r.id)
    return a && a.working_minutes > 0 && a.full_leave
  })
  const partial = reports.filter((r) => {
    const a = availability.get(r.id)
    return a && a.working_minutes > 0 && !a.full_leave && (a.am_leave || a.pm_leave)
  })
  const upcoming = leaves.filter((l) => l.start_date > today)
  const name = new Map(reports.map((r) => [r.id, r.full_name]))
  const minsFor = (id: string) => ents.filter((e) => e.user_id === id).reduce((s, e) => s + entryMinutes(e), 0)
  const approvedFor = (id: string) => ents.filter((e) => e.user_id === id && e.status === 'approved').reduce((s, e) => s + entryMinutes(e), 0)
  const trackers = reports.filter((r) => r.tracks_time)
  const due = trackers.filter((r) => {
    const a = availability.get(r.id)
    return a && !a.full_leave && a.available_minutes > 0
  })
  const submittedToday = due.filter((r) => ['submitted', 'approved'].includes(todaySheets.get(r.id) ?? '')).length

  return (
    <>
      <h2 className="section-h">My team</h2>
      <div className="stats">
        <Stat label="Assigned people" value={reports.length} sub={`${away.length} away · ${partial.length} on half-day leave`} icon="users" href="/team" />
        <Stat label="Leave to approve" value={counts.leave} tone={counts.leave ? 'warn' : undefined} sub="from your Employees, Team Leaders and PMs" icon="leave" href="/approvals" />
        <Stat label="Timesheets to approve" value={counts.timesheets} tone={counts.timesheets ? 'warn' : undefined} sub="daily timesheets" icon="clock" href="/approvals?tab=timesheets" />
        <Stat label="Submitted today" value={`${submittedToday}/${due.length}`} sub="team timesheets for today" icon="check" />
      </div>

      <div className="grid g2">
        <Card title="Team time this week" flush action={<span className="muted sm">logged vs each person&apos;s schedule</span>}>
          {trackers.length === 0 ? (
            <Empty title="No one on your team tracks time" icon="clock" />
          ) : (
            <div className="tw">
              <table className="compact">
                <thead>
                  <tr><th scope="col">Employee</th><th scope="col">Today</th><th scope="col" className="num">Logged</th><th scope="col" className="num">Scheduled</th><th scope="col" className="num">Leave</th><th scope="col" className="num">Work required</th><th scope="col" className="num">Approved</th></tr>
                </thead>
                <tbody>
                  {trackers.map((r) => {
                    const st = todaySheets.get(r.id)
                    const a = availability.get(r.id)
                    const week = capacity.get(r.id)
                    return (
                      <tr key={r.id}>
                        <td><Person name={r.full_name} sub={r.position ?? undefined} /></td>
                        <td>{a?.full_leave ? <Badge label="Full-day leave" tone="blue" /> : a?.holiday ? <Badge label="Holiday" tone="blue" /> : a?.non_working ? <Badge label="Non-working day" tone="gray" /> : st && st !== 'draft' ? <Badge label={ENTRY_STATUS_LABEL[st][0]} tone={ENTRY_STATUS_LABEL[st][1]} /> : <Badge label="Not submitted" tone="gray" />}</td>
                        <td className="num">{fmtMinutes(minsFor(r.id))}</td>
                        <td className="num muted">{fmtMinutes(week?.scheduled ?? 0)}</td>
                        <td className="num">{fmtMinutes(week?.leave_minutes ?? 0)}</td>
                        <td className="num">{fmtMinutes(week?.available ?? 0)}</td>
                        <td className="num">{fmtMinutes(approvedFor(r.id))}</td>
                      </tr>
                    )
                  })}
                </tbody>
              </table>
            </div>
          )}
        </Card>

        <Card title="Team availability" action={<Link className="btn s ghost" href="/team">Details</Link>}>
          <div className="lab">Away today ({away.length})</div>
          {away.length === 0 ? (
            <p className="muted sm" style={{ margin: '4px 0 12px' }}>No full-day absences.</p>
          ) : (
            <ul className="list" style={{ marginBottom: 12 }}>
              {away.map((r) => {
                const l = awayToday(r.id)
                return (
                  <li className="li" key={r.id}>
                    <Person name={r.full_name} sub={l ? `${LEAVE_LABEL[l.type]} · through ${fmtDate(l.end_date)}` : 'Full-day absence'} />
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
    </>
  )
}
