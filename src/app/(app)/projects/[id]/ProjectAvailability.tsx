import type { AppContext } from '@/lib/auth'
import { addDays, fmtDate, fmtMinutes, mondayOf } from '@/lib/dates'
import { Badge, Empty, Notice, Person, TableScroll } from '@/components/ui'

export type ProjectWeekAvailability = {
  employee_id: string; employee_name: string
  available_minutes: number; planned_minutes: number; free_minutes: number
  overbooked_minutes: number; pending_risk_minutes: number
}

export async function fetchProjectWeekAvailability(supabase: AppContext['supabase'], projectId: string) {
  const rows: ProjectWeekAvailability[] = []
  for (let start = 0; ; start += 500) {
    const { data, error } = await supabase.rpc('project_next_week_availability', { p_project: projectId }).range(start, start + 499)
    if (error) return { rows: [], error: error.message }
    const page = (data ?? []) as ProjectWeekAvailability[]
    rows.push(...page)
    if (page.length < 500) return { rows, error: null }
  }
}

export function AvailabilityTable({ rows, error }: { rows: ProjectWeekAvailability[]; error: string | null }) {
  if (error) return <Notice kind="warn">Next-week availability could not be loaded. Ensure database update 0033 is applied, then refresh.</Notice>
  if (rows.length === 0) return <Empty title="No assigned people to plan next week" icon="users">Assign eligible employees or check the project dates.</Empty>
  return <>
    <TableScroll label="Next-week project availability">
      <table className="compact mobile-records" role="table">
        <thead role="rowgroup"><tr role="row">
          <th scope="col" role="columnheader">Person</th>
          <th scope="col" role="columnheader" className="num">Available for project</th>
          <th scope="col" role="columnheader" className="num">Planned here</th>
          <th scope="col" role="columnheader">Remaining availability</th>
        </tr></thead>
        <tbody role="rowgroup">{rows.map(r => <tr key={r.employee_id} role="row">
          <td role="cell" data-label="Person"><Person name={r.employee_name}/></td>
          <td role="cell" data-label="Available for project" className="num">{fmtMinutes(Number(r.available_minutes))}</td>
          <td role="cell" data-label="Planned here" className="num">{fmtMinutes(Number(r.planned_minutes))}</td>
          <td role="cell" data-label="Remaining availability">
            <b>{fmtMinutes(Number(r.free_minutes))} free</b>
            {Number(r.overbooked_minutes) > 0 && <div><Badge label={fmtMinutes(Number(r.overbooked_minutes))+' overbooked'} tone="amber"/></div>}
            {Number(r.pending_risk_minutes) > 0 && <p className="muted xs">Pending leave may reduce availability by up to {fmtMinutes(Number(r.pending_risk_minutes))}.</p>}
          </td>
        </tr>)}</tbody>
      </table>
    </TableScroll>
    <p className="muted sm p">Availability accounts for working schedules, approved leave and existing commitments elsewhere. Only hours are shown; leave reasons and other projects are private.</p>
  </>
}

export default async function ProjectAvailability({ ctx, project }: { ctx: AppContext; project: { id: string; pm_id: string | null; status: string; start_date: string | null; deadline: string | null } }) {
  if (ctx.profile.role !== 'pm' || project.pm_id !== ctx.profile.id || project.status !== 'active') return null
  const from = addDays(mondayOf(ctx.today), 7)
  const to = addDays(from, 6)
  const outsideDates = (project.start_date && project.start_date > to) || (project.deadline && project.deadline < from)
  const result = outsideDates ? null : await fetchProjectWeekAvailability(ctx.supabase, project.id)
  return <section className="card flush mb" id="next-week-availability" aria-labelledby="next-week-heading">
    <div className="ch"><div><h2 id="next-week-heading">Next-week availability</h2><p className="muted sm">{fmtDate(from)} – {fmtDate(to)} · assigned people only</p></div></div>
    {result ? <AvailabilityTable rows={result.rows} error={result.error}/> : <Empty title="Outside this project's dates" icon="calendar">There is no work scheduled for this project next week.</Empty>}
  </section>
}
