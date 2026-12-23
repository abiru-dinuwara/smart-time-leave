import { redirect } from 'next/navigation'
import { requireContext } from '@/lib/auth'
import { TEAM_OVERVIEW_ROLES } from '@/lib/permissions'
import { TableScroll, Avatar, Badge, Empty, Notice, PageHead, Stat } from '@/components/ui'
import { fmtMinutes, fmtRange, n1 } from '@/lib/dates'
import { availabilityState } from '@/lib/team-availability'
import { LEAVE_LABEL, hasPersonalWorkflow, roleLabel, rolesApprovedBy, type LeaveRequest, type Profile, type TeamAvailabilityRow } from '@/lib/types'

export const metadata = { title: 'Team' }

export default async function TeamPage() {
  const { supabase, profile, today } = await requireContext()
  // HR and the CHRO see everyone; Managers see the people assigned to them.
  const seesAll = profile.role === 'hr' || profile.role === 'chro'
  if (!TEAM_OVERVIEW_ROLES.includes(profile.role)) redirect('/')
  const isManager = !seesAll

  let q = supabase.from('profiles').select('id, full_name, position, role, department, manager_id, tracks_time').eq('active', true).order('full_name')
  // A Manager's team = people validly assigned to them (Employee, Team Leader, PM), as on the dashboard and in Approvals.
  if (isManager) q = q.eq('manager_id', profile.id).in('role', rolesApprovedBy('manager'))
  const { data } = await q
  // CEO and System Administrator have no personal timesheet or leave: never counted in availability.
  const people = ((data ?? []) as Pick<Profile, 'id' | 'full_name' | 'position' | 'role' | 'department' | 'manager_id' | 'tracks_time'>[])
    // availability is about leave and schedules, not time tracking: people who do not
    // track time still take leave and are shown (BUG-DB-05)
    .filter((p) => hasPersonalWorkflow(p.role))
  const ids = people.map((p) => p.id)

  const [{ data: lv, error: lvErr }, { data: avData, error: avErr }] = await Promise.all([
    ids.length
      ? supabase.from('leave_requests').select('user_id, type, start_date, end_date, status').in('user_id', ids).in('status', ['approved', 'pending']).gte('end_date', today).order('start_date')
      : Promise.resolve({ data: [], error: null }),
    supabase.rpc('team_availability', { p_date: today }),
  ])
  const leaves = (lv ?? []) as Pick<LeaveRequest, 'user_id' | 'type' | 'start_date' | 'end_date' | 'status'>[]
  const avail = new Map(((avData ?? []) as TeamAvailabilityRow[]).map((a) => [a.user_id, a]))
  const out = (id: string) => leaves.find((l) => l.user_id === id && l.status === 'approved' && l.start_date <= today && today <= l.end_date)
  const next = (id: string) => leaves.find((l) => l.user_id === id && l.start_date > today)
  const names = new Map(people.map((p) => [p.id, p.full_name]))
  const manager = (p: Pick<Profile, 'manager_id'>) => (p.manager_id ? names.get(p.manager_id) ?? '—' : '—')
  // Use the schedule-based availability state rather than counting every leave request as a full absence.
  const awayCount = people.filter((p) => availabilityState(avail.get(p.id)) === 'away').length
  const partialCount = people.filter((p) => { return availabilityState(avail.get(p.id)) === 'partial' }).length
  const conflictCount = people.filter((p) => avail.get(p.id)?.open_conflict).length

  // Schedule-aware "today" status, worst-first.
  function Today({ id }: { id: string }) {
    const a = avail.get(id)
    if (!a) return <Badge label="—" tone="gray" icon={false} />
    if (a.holiday) return <Badge label="Holiday" tone="blue" icon={false} />
    if (a.non_working) return <Badge label="Non-working day" tone="gray" icon={false} />
    if (a.full_leave) return <Badge label={`Away${out(id) ? ` (${LEAVE_LABEL[out(id)!.type]})` : ''}`} tone="blue" />
    if (a.am_leave) return <Badge label="Morning leave" tone="amber" icon={false} />
    if (a.pm_leave) return <Badge label="Afternoon leave" tone="amber" icon={false} />
    return <Badge label="Available" tone="green" icon={false} />
  }

  return (
    <>
      <PageHead title={isManager ? 'Team Availability' : 'Employee Overview'} sub={isManager ? 'The people who report to you, measured against their working schedules.' : 'Everyone in the company, measured against their working schedules.'} />
      {(lvErr || avErr) && <Notice kind="bad">Some availability information could not be loaded. The figures below may be incomplete — refresh to try again.</Notice>}
      <div className="stats">
        <Stat label="People" value={people.length} sub={avErr || people.some(p=>!avail.has(p.id)) ? "Availability incomplete" : `${people.filter(p=>["available","partial"].includes(availabilityState(avail.get(p.id)))).length} available today · ${people.filter(p=>availabilityState(avail.get(p.id))==="nonworking").length} not scheduled`} />
        <Stat label="Away today" value={awayCount} sub={partialCount ? `plus ${partialCount} on a half-day` : 'on approved leave'} />
        <Stat label="Pending requests" value={leaves.filter((l) => l.status === 'pending').length} />
        <Stat label="Open conflicts" value={conflictCount} tone={conflictCount ? 'bad' : undefined} sub="work logged on leave days" />
      </div>
      <div className="card flush">
        {people.length === 0 ? (
          <Empty title="No one to show yet">{isManager ? 'People appear here once the System Administrator assigns them to you as their Manager.' : 'Add people from the People page.'}</Empty>
        ) : (
          <TableScroll label="Team availability">
            <table>
              <thead><tr><th>Name</th><th>Role</th><th>Department</th>{!isManager && <th>Manager</th>}<th>Today</th><th className="num">Available</th><th>Next leave</th></tr></thead>
              <tbody>
                {people.map((p) => {
                  const n = next(p.id)
                  const a = avail.get(p.id)
                  return (
                    <tr key={p.id}>
                      <td><div className="row"><Avatar name={p.full_name} /><div><b>{p.full_name}</b><div className="muted xs">{p.position ?? roleLabel(p.role)}</div></div></div></td>
                      <td>{roleLabel(p.role)}</td>
                      <td>{p.department ?? '—'}</td>
                      {!isManager && <td>{manager(p)}</td>}
                      <td><div className="row tight"><Today id={p.id} />{a?.open_conflict && <Badge label="Conflict" tone="red" />}</div></td>
                      <td className="num nowrap">{a ? fmtMinutes(a.available_minutes) : '—'}{a && a.working_minutes > 0 && a.available_minutes > 0 && a.available_minutes < a.working_minutes ? <div className="muted xs">of {n1(a.working_minutes / 60)}h</div> : null}</td>
                      <td className="sm">{n ? `${fmtRange(n.start_date, n.end_date)} · ${n.status}` : <span className="muted">—</span>}</td>
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </TableScroll>
        )}
      </div>
    </>
  )
}
