import Link from 'next/link'
import { redirect } from 'next/navigation'
import { requireContext } from '@/lib/access/auth'
import { UTILISATION_ROLES } from '@/lib/access/permissions'
import { Bar, Card, Empty, Notice, PageHead, Stat, TableScroll, Tabs, one, type SP } from '@/components/ui'
import { Icon } from '@/components/Icon'
import { fmtDate, n1 } from '@/lib/shared/dates'
import { BAND_LABEL, hours, pct } from '@/lib/capacity/capacity-plan'
import { departmentRows, fetchOverview, kpisOf, PERIOD_LABEL, periodRange, trendRows, type Period } from '@/lib/capacity/utilisation'

export const metadata = { title: 'Utilisation' }

const H = (m: number) => `${n1(hours(m))} h`
const bucketLabel = (iso: string, unit: 'week' | 'month') =>
  unit === 'month' ? fmtDate(iso, { month: 'short', year: '2-digit' }) : fmtDate(iso, { day: 'numeric', month: 'short' })

/**
 * Leadership utilisation (update 0023). Every number is an organisation total built from approved
 * work and real schedules: no names, no leave reasons, no calendar or Jira detail.
 *
 *   utilisation = approved worked hours ÷ available hours   (totals, never an average of percentages)
 *   available   = scheduled hours − approved leave hours
 *   planned     = hours booked on project plans
 * Draft and submitted timesheets are not counted as worked, and utilisation is never capped at 100%.
 */
export default async function InsightsPage({ searchParams }: { searchParams: SP }) {
  const { supabase, profile, today } = await requireContext()
  if (!UTILISATION_ROLES.includes(profile.role)) redirect('/')
  const sp = await searchParams
  const period = (['month', 'last_month', 'quarter', 'ytd'] as Period[]).includes(one(sp.period) as Period)
    ? (one(sp.period) as Period) : 'month'
  const { from, to, unit } = periodRange(period, today)
  const { data: o, error } = await fetchOverview(supabase, from, to, unit)

  return (
    <>
      <PageHead
        title="Workforce utilisation"
        sub={`How much of the available working time was actually worked, ${fmtDate(from, { day: 'numeric', month: 'short' })} – ${fmtDate(to, { day: 'numeric', month: 'short', year: 'numeric' })}.`}
      >
        {profile.role !== "ceo" && <Link className="btn" href="/capacity"><Icon name="trend" size={15} /> Capacity plan</Link>}
        <Link className="btn" href="/reports"><Icon name="download" size={15} /> Reports</Link>
      </PageHead>

      <Tabs
        current={period}
        items={(['month', 'last_month', 'quarter', 'ytd'] as Period[]).map((p) => ({
          key: p, label: PERIOD_LABEL[p], href: `/insights?period=${p}`,
        }))}
      />

      {error && <Notice kind="bad">{error}</Notice>}
      {!error && o && <Body o={o} unit={unit} executive={profile.role === "ceo"} />}
    </>
  )
}

function Body({ o, unit, executive }: { o: NonNullable<Awaited<ReturnType<typeof fetchOverview>>['data']>; unit: 'week' | 'month'; executive: boolean }) {
  const k = kpisOf(o)
  const depts = departmentRows(o)
  const trend = trendRows(o)
  if (o.active_employees === 0) {
    return <div className="card"><Empty title="No active employees yet" icon="users">Numbers appear once people have a working schedule.</Empty></div>
  }
  const maxAvailable = Math.max(1, ...trend.map((t) => t.available))

  return (
    <>
      <div className="stats">
        <Stat label="Workforce utilisation" value={pct(k.utilisation)}
          sub={`${H(o.worked_minutes)} approved of ${H(o.available_minutes)} available · ${BAND_LABEL[k.band]}`}
          tone={k.band === 'over' ? 'warn' : k.band === 'low' ? 'bad' : undefined} icon="trend" />
        <Stat label="Available capacity" value={H(o.available_minutes)}
          sub={`${H(o.scheduled_minutes)} scheduled − ${H(o.leave_minutes)} approved leave`} icon="calendar" />
        <Stat label="Active employees" value={o.active_employees}
          sub={`${o.timesheets_waiting} timesheet${o.timesheets_waiting === 1 ? '' : 's'} waiting for approval`}
          tone={o.timesheets_waiting ? 'warn' : undefined} icon="users" href={executive ? undefined : "/approvals/history?status=pending"} />
        <Stat label="Overallocated people" value={o.overallocated_people}
          sub={o.overallocated_people ? `${H(o.overallocated_minutes)} more planned than available` : 'nobody is over capacity'}
          tone={o.overallocated_people ? 'bad' : undefined} icon="alert" href={executive ? undefined : "/capacity"} />
      </div>

      <div className="grid g2">
        <Card title="Planned effort against actual">
          <dl className="kv">
            <div><dt>Planned project effort</dt><dd>{H(o.planned_minutes)}{k.plannedUse !== null && <span className="muted sm"> · {pct(k.plannedUse)} of available</span>}</dd></div>
            <div><dt>Approved worked effort</dt><dd>{H(o.worked_minutes)}</dd></div>
            <div><dt>Variance</dt><dd className={k.variance.minutes < 0 ? 'warn-text' : undefined}>
              {k.variance.minutes >= 0 ? '+' : '−'}{H(Math.abs(k.variance.minutes))}
              {k.variance.ratio !== null && <span className="muted sm"> · worked {pct(k.variance.ratio)} of plan</span>}
            </dd></div>
            <div><dt>People with no planned work</dt><dd>{o.people_without_plan}</dd></div>
          </dl>
          <p className="muted xs">
            Planned effort comes from the project plans. A variance is not automatically a problem: work is often
            done outside a plan, and not every project is planned in hours.
          </p>
        </Card>

        <Card title="Leave impact">
          <dl className="kv">
            <div><dt>Approved leave in this period</dt><dd>{H(o.leave_minutes)}{k.leaveShare !== null && <span className="muted sm"> · {pct(k.leaveShare)} of scheduled time</span>}</dd></div>
            <div><dt>Approved leave, next 30 days</dt><dd>{H(Number(o.upcoming_leave?.minutes ?? 0))} <span className="muted sm">· {Number(o.upcoming_leave?.days ?? 0)} days · {Number(o.upcoming_leave?.people ?? 0)} people</span></dd></div>
            <div><dt>Leave still pending</dt><dd>{H(o.pending_leave_minutes)} <span className="muted sm">· not deducted from capacity</span></dd></div>
          </dl>
          <p className="muted xs">Pending leave is a risk, not a loss: it is only deducted once it is approved.</p>
        </Card>
      </div>

      <Card title={`Utilisation by ${unit === 'month' ? 'month' : 'week'}`} flush>
        <TableScroll label="Utilisation trend">
          <table>
            <thead>
              <tr>
                <th>{unit === 'month' ? 'Month' : 'Week of'}</th>
                <th className="num">Available</th><th className="num">Worked</th>
                <th className="num">Planned</th><th className="num">Utilisation</th><th>Share of the period</th>
              </tr>
            </thead>
            <tbody>
              {trend.map((t) => (
                <tr key={t.bucket}>
                  <td className="nowrap"><b>{bucketLabel(t.bucket, unit)}</b>{t.future && <span className="muted xs"> · not finished</span>}</td>
                  <td className="num">{H(t.available)}</td>
                  <td className="num">{H(t.worked)}</td>
                  <td className="num">{t.planned ? H(t.planned) : <span className="muted">—</span>}</td>
                  <td className="num"><b>{pct(t.ratio)}</b></td>
                  <td style={{ minWidth: 150 }}>
                    <Bar value={t.available / maxAvailable} tone={t.ratio === null ? 'a' : t.ratio > 1 ? 'r' : t.ratio >= 0.6 ? 'g' : 'a'}
                      label={`${bucketLabel(t.bucket, unit)}: ${H(t.available)} available, ${H(t.worked)} worked`} />
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </TableScroll>
      </Card>

      <Card title="Departments" flush action={<span className="muted sm">approved worked hours ÷ available hours</span>}>
        <TableScroll label="Utilisation by department">
          <table>
            <thead>
              <tr>
                <th>Department</th><th className="num">People</th><th className="num">Available</th>
                <th className="num">Worked</th><th className="num">Planned</th><th className="num">Leave</th>
                <th className="num">Utilisation</th><th>How it compares</th>
              </tr>
            </thead>
            <tbody>
              {depts.map((d) => (
                <tr key={d.department}>
                  <td><b>{d.department}</b></td>
                  <td className="num">{d.people}</td>
                  <td className="num">{H(d.available)}</td>
                  <td className="num">{H(d.worked)}</td>
                  <td className="num">{d.planned ? H(d.planned) : <span className="muted">—</span>}</td>
                  <td className="num">{H(d.leave)}</td>
                  <td className="num"><b>{pct(d.ratio)}</b><div className="xs muted">{BAND_LABEL[d.band]}</div></td>
                  <td style={{ minWidth: 150 }}>
                    <Bar value={Math.min(1.5, d.ratio ?? 0) / 1.5} tone={d.band === 'over' ? 'r' : d.band === 'low' ? 'a' : 'g'}
                      label={`${d.department}: ${pct(d.ratio)} utilisation`} />
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </TableScroll>
      </Card>

      <Card title="What these numbers mean">
        <ul className="defs">
          <li><b>Available capacity</b> — each person&apos;s own scheduled working hours for the period, minus company holidays and <b>approved</b> leave. Pending leave is never deducted.</li>
          <li><b>Approved worked hours</b> — hours from timesheets an approver has approved. Drafts, hours awaiting approval and unconfirmed calendar or Jira suggestions are never counted.</li>
          <li><b>Utilisation</b> — approved worked hours ÷ available hours for the whole group. It is not an average of individual percentages, and it is not capped: above 100% means more was worked than was available.</li>
          <li><b>Planned effort</b> — hours booked on project plans for the period. Approved leave does not reduce a plan, which is how an overallocation shows up.</li>
          <li><b>Overallocated</b> — more hours are planned for someone than they have available.</li>
        </ul>
        <p className="muted xs">Leave reasons, calendar titles and Jira activity are never part of this page.</p>
      </Card>
    </>
  )
}
