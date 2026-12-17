import Link from 'next/link'
import { Avatar, Card, Empty, Notice, Stat, TableScroll } from '@/components/ui'
import { Icon } from '@/components/Icon'
import { fmtDate, n1 } from '@/lib/dates'
import {
  buildMatrix, cellSummary, hours, pct, STATE_LABEL, STATE_TONE, stateOf, utilisation,
  type Cell, type PlanRow,
} from '@/lib/capacity-plan'
import { roleLabel } from '@/lib/types'

export interface MatrixProps {
  rows: PlanRow[]
  unit: 'week' | 'month'
  breakdown: { user_id: string; project_id: string; code: string; project_name: string; allocated_minutes: number }[]
  error: string | null
}

const bucketLabel = (iso: string, unit: 'week' | 'month') =>
  unit === 'month'
    ? fmtDate(iso, { month: 'short', year: 'numeric' })
    : fmtDate(iso, { day: 'numeric', month: 'short' })

/**
 * The resource allocation matrix: one row per person, one column per week or month, each cell
 * coloured AND labelled (colour is never the only signal). Planned work comes from the project
 * plans; approved leave is already taken off the available hours; pending leave is a risk flag.
 */
export default function PlanMatrix({ rows, unit, breakdown, error }: MatrixProps) {
  if (error) {
    return <Notice kind="bad">{error}</Notice>
  }
  const { people, buckets, totals, grand } = buildMatrix(rows)
  if (people.length === 0) {
    return (
      <div className="card">
        <Empty title="Nobody to plan yet" icon="users">
          People appear here once they have a working schedule and are in your team or on the project.
        </Empty>
      </div>
    )
  }

  const overPeople = people.filter((p) => p.total.over > 0)
  const unplanned = people.filter((p) => p.total.planned === 0 && p.total.available > 0)
  const byPerson = new Map<string, { code: string; name: string; minutes: number }[]>()
  for (const b of breakdown) {
    const list = byPerson.get(b.user_id) ?? []
    list.push({ code: b.code, name: b.project_name, minutes: Number(b.allocated_minutes) })
    byPerson.set(b.user_id, list)
  }

  return (
    <>
      <div className="stats">
        <Stat label="Available capacity" value={`${n1(hours(grand.available))} h`}
          sub={`${n1(hours(grand.scheduled))} h scheduled − ${n1(hours(grand.leave))} h approved leave`} icon="trend" />
        <Stat label="Planned work" value={`${n1(hours(grand.planned))} h`}
          sub={grand.allocation === null ? 'no available time' : `${pct(grand.allocation)} of available capacity`}
          tone={grand.allocation !== null && grand.allocation > 1 ? 'warn' : undefined} icon="folder" />
        <Stat label="Still free" value={`${n1(hours(Math.max(0, grand.remaining)))} h`}
          sub={`${unplanned.length} ${unplanned.length === 1 ? 'person has' : 'people have'} no planned work`} icon="calendar" />
        <Stat label="Overallocated" value={overPeople.length}
          sub={overPeople.length ? `${n1(hours(grand.over))} h more planned than available` : 'nobody is over capacity'}
          tone={overPeople.length ? 'bad' : undefined} icon="alert" />
      </div>

      {overPeople.length > 0 && (
        <Notice kind="warn" title="More work is planned than these people can do">
          <ul style={{ listStyle: 'disc', paddingLeft: 18, marginTop: 4 }}>
            {overPeople.slice(0, 6).map((p) => (
              <li key={p.id}>
                <b>{p.name}</b>: {n1(hours(p.total.planned))} h planned, {n1(hours(p.total.available))} h available
                {' '}(<b>{n1(hours(p.total.over))} h too much</b>){p.total.pending > 0 && <> · {n1(hours(p.total.pending))} h of leave still pending</>}
              </li>
            ))}
            {overPeople.length > 6 && <li>…and {overPeople.length - 6} more.</li>}
          </ul>
        </Notice>
      )}

      <Card title={`Capacity by ${unit === 'month' ? 'month' : 'week'}`} flush
        action={<Legend />}>
        <TableScroll label="Resource allocation matrix">
          <table className="matrix">
            <thead>
              <tr>
                <th scope="col">Person</th>
                {buckets.map((b) => <th key={b} scope="col" className="num nowrap">{bucketLabel(b, unit)}</th>)}
                <th scope="col" className="num">Total</th>
              </tr>
            </thead>
            <tbody>
              {people.map((p) => (
                <tr key={p.id}>
                  <th scope="row" className="matrix-name">
                    <div className="row">
                      <Avatar name={p.name} />
                      <div>
                        <b>{p.name}</b>
                        <div className="muted xs">
                          {p.department}{p.role ? ` · ${roleLabel(p.role)}` : ''}
                          {(byPerson.get(p.id)?.length ?? 0) > 0 && (
                            <> · {byPerson.get(p.id)!.map((x) => `${x.code} ${n1(hours(x.minutes))} h`).join(', ')}</>
                          )}
                        </div>
                      </div>
                    </div>
                  </th>
                  {buckets.map((b) => <MatrixCell key={b} cell={p.cells.get(b)} who={p.name} when={bucketLabel(b, unit)} />)}
                  <MatrixCell cell={p.total} who={p.name} when="in total" total />
                </tr>
              ))}
            </tbody>
            <tfoot>
              <tr>
                <th scope="row">Everyone</th>
                {buckets.map((b) => {
                  const t = totals.get(b)
                  return (
                    <td key={b} className="num nowrap">
                      <b>{n1(hours(t?.available ?? 0))} h</b>
                      <div className="xs muted">{t && t.planned > 0 ? `${n1(hours(t.planned))} h planned` : 'no plan'}</div>
                    </td>
                  )
                })}
                <td className="num nowrap"><b>{n1(hours(grand.available))} h</b><div className="xs muted">{n1(hours(grand.planned))} h planned</div></td>
              </tr>
            </tfoot>
          </table>
        </TableScroll>
      </Card>

      <p className="muted sm">
        Available hours are each person&apos;s own working schedule minus company holidays and <b>approved</b> leave.
        Pending leave is flagged (⧗) but never deducted — it may still be rejected. Planned hours come from the
        project plans on each <Link href="/projects">project page</Link>.
      </p>
    </>
  )
}

function MatrixCell({ cell, who, when, total }: { cell?: Cell; who: string; when: string; total?: boolean }) {
  if (!cell) return <td className="num muted">—</td>
  const s = stateOf(cell)
  const summary = cellSummary(cell, who, when)
  const u = utilisation(cell.planned, cell.available)
  return (
    <td className={`num nowrap cap-cell cap-${STATE_TONE[s]}${total ? ' cap-total' : ''}`} title={summary}>
      <span className="sr-only">{summary}</span>
      <span aria-hidden="true">
        {s === 'non_working' ? <span className="muted">Non-working</span> : (
          <>
            <b>{n1(hours(cell.available))} h</b>
            <span className="muted"> free {n1(hours(Math.max(0, cell.remaining)))} h</span>
            <div className="xs">
              {s === 'full_leave' ? 'On leave'
                : cell.planned === 0 ? <span className="muted">No planned work</span>
                : <>{pct(u)} planned{cell.over > 0 && <b> · {n1(hours(cell.over))} h over</b>}</>}
              {cell.pending > 0 && <span title="Pending leave, not deducted"> ⧗{n1(hours(cell.pending))}</span>}
            </div>
          </>
        )}
      </span>
    </td>
  )
}

function Legend() {
  const items: { tone: string; label: string }[] = [
    { tone: 'green', label: STATE_LABEL.free },
    { tone: 'amber', label: STATE_LABEL.tight },
    { tone: 'red', label: STATE_LABEL.over },
    { tone: 'blue', label: STATE_LABEL.full_leave },
    { tone: 'grey', label: STATE_LABEL.non_working },
  ]
  return (
    <ul className="cap-legend" aria-label="What the colours mean">
      {items.map((i) => (
        <li key={i.tone}><span className={`cap-dot cap-${i.tone}`} aria-hidden="true" /> {i.label}</li>
      ))}
    </ul>
  )
}
