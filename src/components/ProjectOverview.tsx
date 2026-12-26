import Link from 'next/link'
import { Avatar, Badge, Bar, Empty, Person, TableScroll, Tag } from './ui'
import { Icon } from './Icon'
import { fmtDate, fmtMinutes, n1 } from '@/lib/dates'
import { budgetSummary, effortTotals, signedEffort, allocationBudget, type ProjectEffortRow } from '@/lib/project-effort'

export function EffortTable({ rows, error }: { rows: ProjectEffortRow[]; error?: string | null }) {
  if (error) return <p className="pm-panel-note text-bad" role="alert">Weekly effort unavailable. Refresh to try again.</p>
  const people = rows.filter(r => r.employee_id)
  if (!people.length) return <Empty title="No people or recorded effort yet" icon="users" />
  const total = effortTotals(rows)
  return <TableScroll label="Team plans and recorded effort">
    <table className="effort-table compact mobile-records" role="table">
      <thead role="rowgroup"><tr role="row"><th scope="col" role="columnheader">Person</th><th scope="col" role="columnheader">Assignment</th><th scope="col" role="columnheader" className="num">Planned</th><th scope="col" role="columnheader" className="num">Approved</th><th scope="col" role="columnheader" className="num">Pending</th><th scope="col" role="columnheader" className="num">Draft / changes</th><th scope="col" role="columnheader" className="num" title="Approved minus planned in the same period">Variance</th></tr></thead>
      <tbody role="rowgroup">{people.map(r => <tr key={r.employee_id} role="row">
        <td role="cell" data-label="Person"><Person name={r.employee_name} sub={r.department}/></td>
        <td role="cell" data-label="Assignment"><Badge label={r.team_status} tone={r.team_status === 'Assigned' ? 'green' : r.team_status === 'Project manager' ? 'blue' : 'gray'} /></td>
        <td role="cell" data-label="Planned" className="num"><b>{fmtMinutes(r.planned_minutes)}</b>{r.team_status === 'Assigned' && Number(r.planned_minutes) === 0 && <div className="muted xs">No plan this week</div>}</td>
        <td role="cell" data-label="Approved" className="num">{fmtMinutes(r.approved_minutes)}</td><td role="cell" data-label="Pending" className="num">{fmtMinutes(r.pending_minutes)}</td><td role="cell" data-label="Draft / changes" className="num">{fmtMinutes(r.draft_minutes)}</td><td role="cell" data-label="Variance" className="num">{signedEffort(Number(r.approved_minutes)-Number(r.planned_minutes),fmtMinutes)}</td>
      </tr>)}</tbody>
      <tfoot><tr><th colSpan={2}>Total</th><td className="num">{fmtMinutes(total.planned)}</td><td className="num">{fmtMinutes(total.approved)}</td><td className="num">{fmtMinutes(total.pending)}</td><td className="num">{fmtMinutes(total.draft)}</td><td className="num">{signedEffort(total.approved-total.planned,fmtMinutes)}</td></tr></tfoot>
    </table>
  </TableScroll>
}

export type OverviewProject = {
  id: string; code: string; name: string; deadline: string | null; planned_hours: number; prior_hours: number
  description?: string; status?: string
}
export function ProjectOverview({ project: p, today, teamCount, confirmed, rows, effortError, manager, showTeam, allAllocated, canManage = true, showAvailability = false }: {
  project: OverviewProject; today: string; teamCount: number | null
  confirmed: { approved_hours: number; pending_hours: number } | null
  allAllocated?: number | null; rows?: ProjectEffortRow[]; effortError?: string | null; manager?: string | null; showTeam?: boolean; canManage?: boolean; showAvailability?: boolean
}) {
  const archived = p.status === 'archived'
  const late = !archived && !!p.deadline && p.deadline < today
  // A missing effort result is unavailable, not zero; keep it distinct from a project with no recorded time.
  const b = confirmed && budgetSummary(Number(p.planned_hours), Number(p.prior_hours), Number(confirmed.approved_hours), Number(confirmed.pending_hours))
  // The allocation budget and recorded-effort budget measure different things.
  const ab = allAllocated == null ? null : allocationBudget(Number(p.planned_hours),Number(p.prior_hours),allAllocated)
  const t = rows && !effortError ? effortTotals(rows) : null
  const assigned = (rows ?? []).filter(r => r.employee_id && r.team_status === 'Assigned')
  const noPlan = assigned.filter(r => Number(r.planned_minutes) === 0).length
  return <article className="card project-overview-card">
    <header className="project-card-heading">
      <div className="project-symbol"><Icon name="folder" size={22}/></div>
      <div className="grow"><div className="row tight"><Tag tone="primary">{p.code}</Tag><Badge label={archived ? 'Archived' : 'Active'} tone={archived ? 'gray' : 'green'}/></div>
        <h3><Link href={`/projects/${p.id}`}>{p.name}</Link></h3>
        {manager && <p className="muted xs">Managed by {manager}</p>}
      </div>
      <Link className="btn s project-open" href={`/projects/${p.id}`} aria-label={`Open ${p.name}`}>Open <Icon name="right" size={14}/></Link>
    </header>
    {p.description && <p className="muted sm project-card-description">{p.description}</p>}
    <dl className="project-card-metrics">
      <div><dt>Assigned employees</dt><dd>{teamCount ?? '—'}</dd></div>
      {allAllocated !== undefined && <div><dt>Total allocated</dt><dd>{allAllocated === null ? "—" : fmtMinutes(allAllocated)}</dd></div>}
      {rows !== undefined && <div><dt>Planned this week</dt><dd>{t ? fmtMinutes(t.planned) : '—'}</dd></div>}
      <div><dt>Deadline</dt><dd className={late ? 'text-bad' : ''}>{p.deadline ? fmtDate(p.deadline, { day: 'numeric', month: 'short', year: 'numeric' }) : 'Not set'}</dd>{late && <span className="text-bad xs">Deadline passed</span>}</div>
    </dl>
    <div className="project-card-budget">
      <div className="row between"><span className="sm muted">Lifetime effort budget</span><b>{b ? `${n1(b.used)}h${b.ratio === null ? '' : ` / ${n1(Number(p.planned_hours))}h`}` : 'Unavailable'}</b></div>
      {b && b.ratio !== null && <Bar value={b.ratio} tone={b.ratio > 1 ? 'r' : b.ratio >= .85 ? 'a' : undefined} label={`${p.code} effort budget used`}/>}
      {ab && ab.unallocated !== null && <div className="sm">Budget not yet allocated: <b>{ab.unallocated < 0 ? `${fmtMinutes(-ab.unallocated)} over` : fmtMinutes(ab.unallocated)}</b></div>}
      <div className="row between xs"><span className={b && b.remaining !== null && b.remaining < 0 ? 'text-bad' : 'muted'}>{b ? b.remaining === null ? 'No budget set' : `${n1(Math.abs(b.remaining))}h ${b.remaining < 0 ? 'over budget' : 'budget left'}` : 'Confirmed hours unavailable'}</span>{b && <span className="muted">{n1(b.pending)}h awaiting approval</span>}</div>
    </div>
    {showTeam && <div className="project-card-team">
      <div className="row between"><b className="sm">Team · weekly planned hours</b>{!archived && !effortError && noPlan > 0 && <Badge label={`${noPlan} without a plan this week`} tone="amber"/>}</div>
      {effortError ? <p className="muted sm">Team information unavailable.</p> : assigned.length ? <ul className="team-preview">{assigned.slice(0,4).map(r => <li key={r.employee_id}><Avatar name={r.employee_name}/><span>{r.employee_name} <b className="team-preview-hours">{fmtMinutes(r.planned_minutes)}</b></span></li>)}{assigned.length > 4 && <li className="muted sm">+{assigned.length-4} more</li>}</ul> : <p className="muted sm">No eligible assigned employees.</p>}
      <details className="pm-disclosure"><summary>All people &amp; weekly effort <Icon name="right" size={15}/></summary><EffortTable rows={rows ?? []} error={effortError}/></details>
    </div>}
    <footer className="project-card-actions">
      <Link className="btn s" href={`/projects/${p.id}?tab=team`}><Icon name="users" size={15}/> {canManage && !archived ? 'Manage team' : 'View team'}</Link>
      <Link className="btn s" href={`/projects/${p.id}?tab=plan`}><Icon name="calendar" size={15}/> {canManage && !archived ? showAvailability ? 'Plan & availability' : 'Plan hours' : 'View plans'}</Link>
      {!archived && <Link className="btn s ghost" href={`/reports?report=project_effort&project=${p.id}`}><Icon name="chart" size={15}/> Effort report</Link>}
    </footer>
  </article>
}
