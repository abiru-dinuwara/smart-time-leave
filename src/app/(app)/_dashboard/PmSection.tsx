import Link from 'next/link'
import type { AppContext } from '@/lib/auth'
import { Card, Empty, Stat, Tag, Notice } from '@/components/ui'
import { addDays, fmtDate, fmtDay, fmtMinutes, mondayOf, n1 } from '@/lib/dates'
import { effortTotals, fetchProjectEffort, fetchAllocationTotals, allocationTotals } from '@/lib/project-effort'
import type { Project } from '@/lib/types'
import { ProjectOverview } from '@/components/ProjectOverview'
import { Icon } from '@/components/Icon'

type Proj = Pick<Project, 'id' | 'code' | 'name' | 'deadline' | 'planned_hours' | 'prior_hours'>
type Mem = { project_id: string; employee_id: string; active: boolean; assigned_at: string; unassigned_at: string | null; employee: { full_name: string } | null }

export default async function PmSection({ ctx }: { ctx: AppContext }) {
  const { supabase, profile, org, today } = ctx
  const from = mondayOf(today)
  const to = addDays(from, 6)
  // Keep weekly effort and lifetime allocations separate; they answer different planning questions.
  const [projectRes, hoursRes, week, allPlans] = await Promise.all([
    supabase.from('projects').select('id, code, name, deadline, planned_hours, prior_hours').eq('pm_id', profile.id).eq('status', 'active').order('code'),
    supabase.rpc('project_hours'),
    fetchProjectEffort(supabase, from, to),
    fetchAllocationTotals(supabase),
  ])
  const projects = (projectRes.data ?? []) as Proj[]
  const ids = projects.map(p => p.id)
  const hours = new Map(((hoursRes.data ?? []) as {project_id:string;approved_hours:number;pending_hours:number}[]).map(h => [h.project_id,h]))
  const rows = week.rows.filter(r => r.project_status === 'active' && ids.includes(r.project_id))
  const totals = effortTotals(rows)
  const assigned = rows.filter(r => r.employee_id && r.team_status === 'Assigned')
  // An employee may work on several projects, but counts only once in the dashboard headcount.
  const distinctPeople = new Set(assigned.map(r => r.employee_id)).size
  // Confirmed effort includes historical hours plus approved entries, not pending timesheets.
  const confirmed = projects.reduce((sum,p) => sum + Number(p.prior_hours) + Number(hours.get(p.id)?.approved_hours ?? 0),0)
  const memRes = ids.length ? await supabase.from('project_members')
    .select('project_id, employee_id, active, assigned_at, unassigned_at, employee:profiles!employee_id(full_name)')
    .in('project_id',ids).order('updated_at',{ascending:false}).limit(12) : {data:[],error:null}
  const changes = ((memRes.data ?? []) as unknown as Mem[]).map(m => ({...m, at:m.unassigned_at ?? m.assigned_at, kind:m.unassigned_at ? 'removed from' : 'added to'})).sort((a,b)=>b.at.localeCompare(a.at)).slice(0,6)
  const codes = new Map(projects.map(p=>[p.id,p.code]))
  return <section className="dashboard-section" aria-labelledby="my-projects">
    <div className="pm-section-heading">
      <div><h2 id="my-projects">Project overview</h2><p className="muted sm">This week · {fmtDate(from)} – {fmtDate(to)}</p></div>
      <Link className="btn" href="/reports"><Icon name="download" size={15}/> Reports</Link>
    </div>
    {(projectRes.error || hoursRes.error || week.error || memRes.error) && <Notice kind="bad">Some project information could not be loaded. Refresh after database update 0027. Missing values are not zero.</Notice>}
    {allPlans.error && <Notice kind="warn">All-date allocated hours unavailable. Apply database update 0030 or refresh.</Notice>}
    <div className="stats">
      <Stat label="Active projects" value={projectRes.error ? '—' : projects.length} sub="that you manage" icon="folder" href="/projects"/>
      <Stat label="People assigned" value={week.error || projectRes.error ? '—' : distinctPeople} sub="Unique employees across projects" icon="users"/>
      <Stat label="Total allocated" value={allPlans.error || projectRes.error ? "—" : fmtMinutes(allocationTotals(allPlans.rows.filter(r=>ids.includes(r.project_id))).planned)} sub="All dates of active projects" icon="calendar" href="/projects"/>
      <Stat label="Planned this week" value={week.error || projectRes.error ? '—' : fmtMinutes(totals.planned)} sub="Across active projects" icon="calendar" href="/projects"/>
      <Stat label="Confirmed effort" value={hoursRes.error || projectRes.error ? '—' : `${n1(confirmed)}h`} sub="Lifetime · earlier + approved hours" icon="trend"/>
    </div>
    <div className="pm-week-strip"><div><span>Weekly approved</span><b>{week.error || projectRes.error ? '—' : fmtMinutes(totals.approved)}</b></div><div><span>Awaiting approval</span><b>{week.error || projectRes.error ? '—' : fmtMinutes(totals.pending)}</b></div><div><span>Draft / changes</span><b>{week.error || projectRes.error ? '—' : fmtMinutes(totals.draft)}</b></div><Link href="/projects" className="btn"><Icon name="trend" size={16}/> View project plans</Link></div>
    <div className="pm-section-heading mt"><h2>My active projects</h2><Link className="btn s" href="/projects">All projects <Icon name="right" size={14}/></Link></div>
    {projects.length === 0 ? <Card><Empty title="No active projects to display" icon="folder"><Link href="/projects">Create or open a project</Link></Empty></Card> :
      <div className="project-card-grid">{projects.map(p => <ProjectOverview key={p.id} project={p} today={today} teamCount={week.error ? null : assigned.filter(r=>r.project_id===p.id).length} confirmed={hoursRes.error ? null : hours.get(p.id) ?? {approved_hours:0,pending_hours:0}} allAllocated={allPlans.error ? null : allocationTotals(allPlans.rows.filter(r=>r.project_id===p.id)).planned} rows={rows.filter(r=>r.project_id===p.id)} effortError={week.error} showTeam showAvailability />)}</div>}
    <details className="card pm-disclosure mt"><summary><h2>Recent team changes</h2><Icon name="right" size={16}/></summary>
      {changes.length===0?<Empty title="No recent assignment changes" icon="users"/>:<ul className="list">{changes.map((c,i)=><li className="li" key={i}><div className="grow sm"><b>{c.employee?.full_name??'Someone'}</b> was {c.kind} <Tag>{codes.get(c.project_id)}</Tag></div><span className="muted xs">{fmtDay(c.at,org.timezone)}</span></li>)}</ul>}
    </details>
  </section>
}
