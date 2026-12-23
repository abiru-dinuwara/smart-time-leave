import Link from 'next/link'
import { redirect } from 'next/navigation'
import type { AppContext } from '@/lib/auth'
import { Avatar, Bar, Card, Empty, Notice, PageHead, Stat, TableScroll, Tabs, one, type SP } from '@/components/ui'
import { Icon } from '@/components/Icon'
import { fmtDate, n1, fmtMinutes } from '@/lib/dates'
import {
  SCOPE_LABEL, SPAN_CHOICES, UNIT_LABEL, WEEK_CHOICES, capacityWarnings, capacityViewParams, capacityAnchor, defaultCapacityScope, fetchAllocationBreakdown, fetchCapacity,
  fetchPlan, horizon, planError, planWindow, pctTone, scopesFor, summariseWeeks,
  type CapacityScope, type CapacityUnit,
} from '@/lib/capacity'
import { fetchAllocationTotals, allocationTotals, allocationBudget, budgetSummary } from '@/lib/project-effort'
import PlanMatrix from './PlanMatrix'
import { roleLabel } from '@/lib/types'

const h = (m: number) => n1(m / 60)
const pct = (r: number) => `${Math.round(r * 100)}%`
const weekLabel = (iso: string) => fmtDate(iso, { day: 'numeric', month: 'short' })

/**
 * Capacity forecast (update 0015): scheduled hours minus approved leave for the coming weeks,
 * with pending leave shown as a risk. Managers see their team; HR and the CHRO see organisation and project scopes.
 */
export default async function CapacityView({ctx,sp}:{ctx:AppContext;sp:Awaited<SP>}) {
  const {supabase,profile,today}=ctx
  const scopes = scopesFor(profile.role)
  if (scopes.length === 0) redirect('/')

  const { view, unit, span, offset, weeks } = capacityViewParams(k => one(sp[k]))
  const requestedScope = one(sp.scope)
  // Treat URL scope parameters as requests, not permissions; the role determines valid scopes.
  const deniedScope = Boolean(requestedScope && !(scopes as string[]).includes(requestedScope))
  const scope = !deniedScope && requestedScope ? requestedScope as CapacityScope : defaultCapacityScope(scopes,one(sp.project))
  const { from, to } = horizon(today, weeks)

  // The project capacity scope is available only to HR and CHRO.
  type Proj = { id: string; code: string; name: string; deadline: string | null; planned_hours: number; prior_hours: number }
  let projects: Proj[] = []
  let projectsError = false
  if (scopes.includes('project')) {
    let q = supabase.from('projects').select('id, code, name, deadline, planned_hours, prior_hours').eq('status', 'active').order('code')
    if (profile.role === 'pm') q = q.eq('pm_id', profile.id)
    const result = await q
    projectsError = Boolean(result.error)
    projects = (result.data ?? []) as Proj[]
  }
  const requestedProject = one(sp.project)
  const selectedUnavailable = scope === 'project' && Boolean(requestedProject) && !projects.some(p => p.id === requestedProject)
  const projectId = scope === 'project'
    ? (selectedUnavailable ? null : requestedProject || projects[0]?.id || null)
    : null
  const project = projects.find((p) => p.id === projectId) ?? null

  const noProject = scope === 'project' && !projectId
  const anchor = capacityAnchor(today,one(sp.anchor))
  const win = planWindow(anchor, unit, span, offset)
  const [planRes, breakdown] = view === 'plan' && !noProject
    ? await Promise.all([
        fetchPlan(supabase, win.from, win.to, scope, projectId, unit),
        fetchAllocationBreakdown(supabase, win.from, win.to, scope, projectId),
      ])
    : [{ rows: [], error: null }, {rows: [], error: null}]

  const [allPlans, actualRes] = view === 'plan' && project ? await Promise.all([fetchAllocationTotals(supabase,project.id),supabase.rpc('project_hours')]) : [{rows:[],error:null},{data:[],error:null}]
  // Compare total allocated effort and recorded effort separately, even when the displayed plan covers only one period.
  const allocated = allocationTotals(allPlans.rows).planned
  const unallocated = project ? allocationBudget(Number(project.planned_hours),Number(project.prior_hours),allocated).unallocated : null
  const actualRow = ((actualRes.data ?? []) as {project_id:string;approved_hours:number;pending_hours:number}[]).find(r=>r.project_id===projectId)
  const actualRemaining = project ? budgetSummary(Number(project.planned_hours),Number(project.prior_hours),Number(actualRow?.approved_hours??0),Number(actualRow?.pending_hours??0)).remaining : null
  const res = view === 'summary' && !noProject ? await fetchCapacity(supabase, from, to, scope, projectId) : { rows: [], error: null }
  const summary = summariseWeeks(res.rows)
  const warnings = capacityWarnings(summary, weekLabel)

  // Project: work left on the plan vs the team's available hours up to the deadline.
  let planCheck: { remaining: number; available: number; deadline: string } | null = null
  if (view === 'summary' && project && project.deadline && project.deadline >= today && Number(project.planned_hours) > 0) {
    const days = Math.round((Date.parse(project.deadline) - Date.parse(today)) / 86_400_000)
    if (days <= 92) {
      const [hoursRes, capRes] = await Promise.all([
        supabase.rpc('project_hours'),
        fetchCapacity(supabase, today, project.deadline, 'project', project.id),
      ])
      const ph = ((hoursRes.data ?? []) as { project_id: string; approved_hours: number; pending_hours: number }[]).find((x) => x.project_id === project.id)
      const used = Number(project.prior_hours) + Number(ph?.approved_hours ?? 0)
      if (!hoursRes.error && !capRes.error) planCheck = {
        remaining: Math.max(0, Number(project.planned_hours) - used),
        available: capRes.rows.reduce((s, r) => s + r.available_minutes, 0) / 60,
        deadline: project.deadline,
      }
    }
  }

  // Per-person grid
  type Person = { id: string; name: string; dept: string; role: string; cells: Map<string, { w: number; a: number; p: number }> }
  const people = new Map<string, Person>()
  for (const r of res.rows) {
    const p = people.get(r.user_id) ?? { id: r.user_id, name: r.full_name, dept: r.department, role: r.role, cells: new Map() }
    p.cells.set(r.week_start, { w: r.working_minutes, a: r.available_minutes, p: r.pending_minutes })
    people.set(r.user_id, p)
  }
  const list = Array.from(people.values()).sort((a, b) => a.name.localeCompare(b.name))
  const first = summary[0]
  const nextWeek = summary[1]

  const qs = (o: Record<string, string | number | null>) => {
    const u = new URLSearchParams()
    if (o.view === "plan") u.set("anchor",anchor)
    for (const [k, v] of Object.entries(o)) if (v !== null && v !== '') u.set(k, String(v))
    return u.toString()
  }
  const csvHref = `/exports/capacity?${qs({ view, scope, weeks, unit, span, offset, project: projectId })}`

  return (
    <>
      <PageHead
        title="Capacity planning"
        sub={view === 'plan'
          ? `Who has time, and what is already planned for them — ${weekLabel(win.from)} to ${fmtDate(win.to, { day: 'numeric', month: 'short', year: 'numeric' })}.`
          : `Scheduled working time minus approved leave, ${weekLabel(from)} – ${fmtDate(to, { day: 'numeric', month: 'short', year: 'numeric' })}. Pending leave is shown as a risk.`}
      >
        {view === 'plan' && projectId && (profile.role === 'pm' || profile.role === 'hr' || profile.role === 'chro') && <Link className="btn primary" href={`/projects/${projectId}?tab=plan`}><Icon name="calendar" size={15}/> Plan hours</Link>}
        {!noProject && <a className="btn" href={csvHref}><Icon name="download" size={15} /> Download CSV</a>}
      </PageHead>

      {projectsError && <Notice kind="bad">Project choices could not be loaded. Refresh to try again.</Notice>}
      {selectedUnavailable && !projectsError && <Notice kind="warn">That project is not available for planning. Choose an active project you manage.</Notice>}
      {deniedScope && <Notice kind="warn">Your role cannot view the requested capacity scope. Showing your permitted scope instead.</Notice>}
      <Tabs
        current={view}
        items={[
          { key: 'plan', label: 'Workload plan', href: `/capacity?${qs({ view: 'plan', scope, unit, span, offset, project: projectId })}` },
          { key: 'summary', label: 'Leave forecast', href: `/capacity?${qs({ view: 'summary', scope, weeks, project: projectId })}` },
        ]}
      />

      {view === 'plan' && <div className="capacity-toolbar">
        <div className="row tight"><span className="muted sm">View by</span>{(['week','month'] as CapacityUnit[]).map(u => <Link key={u} className={unit === u ? "btn s primary" : "btn s"} aria-current={unit === u ? 'page' : undefined} href={`/capacity?${qs({view,scope,project:projectId,unit:u,span: u === unit ? span : SPAN_CHOICES[u][0],offset:u === unit ? offset : 0})}`}>{UNIT_LABEL[u]}</Link>)}</div>
        {project && <span className="sm"><b>{project.code} — {project.name}</b></span>}
      </div>}
      <form className="card filters" method="get" role="search" aria-label="Choose what to forecast">
        <div className="filter-grid">
          {scopes.length > 1 && (
            <div className="fld">
              <label htmlFor="c-scope">Show</label>
              <select id="c-scope" name="scope" defaultValue={scope}>
                {scopes.map((s) => <option key={s} value={s}>{SCOPE_LABEL[s]}</option>)}
              </select>
            </div>
          )}
          {scopes.includes('project') && (
            <div className="fld">
              <label htmlFor="c-project">Project</label>
              <select id="c-project" name="project" defaultValue={projectId ?? ''} disabled={projects.length === 0} required={scope === "project"}>
                {projects.length === 0 ? <option value="">No active projects</option> : <option value="" disabled>Choose a project</option>}
                {projects.map((p) => <option key={p.id} value={p.id}>{p.code} — {p.name}</option>)}
              </select>
            </div>
          )}
          {view === 'plan' ? (
            <>
              <input type="hidden" name="unit" value={unit}/>
              <div className="fld"><label htmlFor="c-anchor">Period starting</label><input id="c-anchor" type="date" name="anchor" defaultValue={win.from} required/></div>
              <div className="fld">
                <label htmlFor="c-span">How far ahead</label>
                <select id="c-span" name="span" defaultValue={String(span)}>
                  {SPAN_CHOICES[unit].map((n) => <option key={n} value={n}>{n} {unit === 'month' ? 'months' : 'weeks'}</option>)}
                </select>
              </div>
            </>
          ) : (
          <div className="fld">
            <label htmlFor="c-weeks">Weeks ahead</label>
            <select id="c-weeks" name="weeks" defaultValue={String(weeks)}>
              {WEEK_CHOICES.map((w) => <option key={w} value={w}>{w} weeks</option>)}
            </select>
          </div>
          )}
        </div>
        <input type="hidden" name="view" value={view} />

        <div className="row">
          <button className="btn primary" type="submit"><Icon name="filter" size={15} /> Apply filters</button>
          {view === 'plan' && (
            <span className="row tight" role="group" aria-label="Move the period">
              <Link className="btn" aria-disabled={offset <= -52} href={`/capacity?${qs({ view, scope, unit, span, project: projectId, offset: Math.max(-52,offset - 1) })}`} aria-label={`Earlier ${unit === 'month' ? 'month' : 'week'}`}>←</Link>
              {(offset !== 0 || anchor !== today) && <Link className="btn" href={`/capacity?${qs({ view, scope, unit, span, project: projectId, anchor:today, offset:0 })}`}>Today</Link>}
              <Link className="btn" aria-disabled={offset >= 52} href={`/capacity?${qs({ view, scope, unit, span, project: projectId, offset: Math.min(52,offset + 1) })}`} aria-label={`Later ${unit === 'month' ? 'month' : 'week'}`}>→</Link>
            </span>
          )}
          {scope === 'project' && scopes.length > 1 && <span className="hint-line">Choose &quot;Project team&quot; in Show, then a project.</span>}
        </div>
      </form>

      {view === 'plan' && project && <Card title="Project effort budget">
        {allPlans.error && <Notice kind="warn">All-date plan totals unavailable. Apply database update 0030 or refresh.</Notice>}
        <div className="stats">
          <Stat label="Fixed effort budget" value={Number(project.planned_hours)>0 ? n1(Number(project.planned_hours))+"h" : "Not set"}/>
          <Stat label="Total allocated" value={allPlans.error ? "—" : fmtMinutes(allocated)} sub="All saved plan dates"/>
          <Stat label="Budget not yet allocated" value={allPlans.error || unallocated===null ? "—" : unallocated<0 ? fmtMinutes(-unallocated)+" over" : fmtMinutes(unallocated)}/>
          <Stat label="Remaining actual budget" value={actualRes.error || actualRemaining===null ? "—" : n1(actualRemaining)+"h"} sub="After prior and approved hours"/>
          <Stat label="Selected project in this period" value={breakdown.error || planRes.error ? "—" : fmtMinutes(breakdown.rows.filter(r=>r.project_id===projectId).reduce((sum,r)=>sum+Number(r.allocated_minutes),0))} sub="Active team · displayed date range"/>
        </div>
      </Card>}
      {view === 'plan' && (
        noProject ? (
          <div className="card"><Empty title="Choose a project" icon="folder">{projects.length === 0 ? 'You have no active projects.' : 'Pick a project above to plan its team.'}</Empty></div>
        ) : (
          <PlanMatrix rows={planRes.rows} unit={unit} breakdown={breakdown.rows} breakdownError={breakdown.error} error={planError(planRes.error)} projectId={projectId} />
        )
      )}

      {view === 'summary' && res.error && <Notice kind="bad">{/could not find the function|does not exist|PGRST202/i.test(res.error) ? 'The capacity forecast needs database update 0015. Ask whoever manages the database to apply it.' : 'The forecast could not be loaded. Refresh to try again.'}</Notice>}

      {view === 'summary' && !res.error && (res.rows.length === 0 ? (
        <div className="card">
          <Empty title="Nobody to forecast yet" icon="users">
            {scope === 'team' && 'People appear here once the System Administrator assigns them to you as their approver.'}
            {scope === 'project' && (projects.length === 0 ? 'You have no active projects.' : 'This project has no active team members yet.')}
            {scope === 'org' && 'There are no active employees with a working schedule.'}
          </Empty>
        </div>
      ) : (
        <>
          <div className="stats">
            {first && <Stat label="This week" value={first.working ? pct(first.ratio) : "—"} sub={`${h(first.available)} of ${h(first.working)} h available · ${first.away} away`} tone={first.ratio < 0.7 ? 'bad' : first.ratio < 0.85 ? 'warn' : undefined} icon="trend" />}
            {nextWeek && <Stat label="Next week" value={nextWeek.working ? pct(nextWeek.ratio) : "—"} sub={`${h(nextWeek.available)} of ${h(nextWeek.working)} h available · ${nextWeek.away} away`} tone={nextWeek.ratio < 0.7 ? 'bad' : nextWeek.ratio < 0.85 ? 'warn' : undefined} icon="calendar" />}
            <Stat label="People" value={list.length} sub={scope === 'project' && project ? `${project.code} team` : SCOPE_LABEL[scope]} icon="users" />
            <Stat label="Pending leave" value={`${h(summary.reduce((s, w) => s + w.pending, 0))} h`} sub="could still be approved" tone={summary.some((w) => w.pending > 0) ? 'warn' : undefined} icon="hourglass" />
          </div>

          {planCheck && (
            <Notice kind={planCheck.remaining > planCheck.available ? 'warn' : 'info'} title={planCheck.remaining > planCheck.available ? 'Remaining effort budget exceeds gross team availability' : 'Remaining effort budget and gross team availability'}>
              {n1(planCheck.remaining)} h of the confirmed effort budget remain on {project!.code}; the team has {n1(planCheck.available)} h available until {fmtDate(planCheck.deadline, { day: 'numeric', month: 'short', year: 'numeric' })} (after approved leave, before other project bookings). This is an upper bound, not proof that the deadline can be met. Pending timesheets are not confirmed effort; see Plan for commitments.
            </Notice>
          )}
          {warnings.length > 0 && (
            <Notice kind="warn" title="Short-staffed weeks">
              <ul style={{ listStyle: 'disc', paddingLeft: 18, marginTop: 4 }}>{warnings.map((w) => <li key={w}>{w}</li>)}</ul>
            </Notice>
          )}

          <Card title="Week by week" flush>
            <TableScroll label="Capacity by week">
              <table>
                <thead><tr><th>Week of</th><th className="num">People</th><th className="num">Scheduled h</th><th className="num">Approved leave h</th><th className="num">Pending leave h</th><th className="num">Available h</th><th>Available</th></tr></thead>
                <tbody>
                  {summary.map((w) => (
                    <tr key={w.week_start}>
                      <td className="nowrap"><b>{weekLabel(w.week_start)}</b></td>
                      <td className="num">{w.people}</td>
                      <td className="num">{h(w.working)}</td>
                      <td className="num">{h(w.leave)}</td>
                      <td className="num">{w.pending ? h(w.pending) : <span className="muted">—</span>}</td>
                      <td className="num"><b>{h(w.available)}</b></td>
                      <td style={{ minWidth: 160 }}><div className="row tight"><Bar value={w.working ? w.ratio : 0} tone={pctTone(w.working ? w.ratio : 0)} label={`Week of ${weekLabel(w.week_start)}`} /><span className="sm nowrap">{w.working ? pct(w.ratio) : "—"}</span></div></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </TableScroll>
          </Card>

          <Card title="By person" flush action={<span className="muted sm">available of scheduled hours · ⧗ pending leave</span>}>
            <TableScroll label="Capacity by person">
              <table>
                <thead><tr><th>Name</th><th>Department</th>{summary.map((w) => <th key={w.week_start} className="num nowrap">{weekLabel(w.week_start)}</th>)}</tr></thead>
                <tbody>
                  {list.map((p) => (
                    <tr key={p.id}>
                      <td><div className="row"><Avatar name={p.name} /><div><b>{p.name}</b><div className="muted xs">{roleLabel(p.role)}</div></div></div></td>
                      <td>{p.dept}</td>
                      {summary.map((w) => {
                        const c = p.cells.get(w.week_start)
                        if (!c || c.w === 0) return <td key={w.week_start} className="num muted">—</td>
                        const low = c.a < c.w / 2
                        return (
                          <td key={w.week_start} className="num nowrap" style={low ? { color: 'var(--err)', fontWeight: 600 } : undefined}>
                            {h(c.a)}<span className="muted xs"> / {h(c.w)}</span>{c.p > 0 && <div className="xs" title="Pending leave that week">⧗ {h(c.p)} h</div>}
                          </td>
                        )
                      })}
                    </tr>
                  ))}
                </tbody>
              </table>
            </TableScroll>
          </Card>
          <p className="muted sm">Hours come from each person&apos;s working schedule (company default or their personal schedule), minus company holidays and approved leave. {profile.role !== "pm" && <><Link href="/team">Today&apos;s availability</Link> shows who is away right now.</>}</p>
        </>
      ))}
    </>
  )
}
