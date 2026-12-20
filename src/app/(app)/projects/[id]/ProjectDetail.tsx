import Link from 'next/link'
import { notFound, redirect } from 'next/navigation'
import type { AppContext } from '@/lib/auth'
import { PROJECT_DETAIL_ROLES } from '@/lib/permissions'
import { UUID_RE } from '@/lib/approval-records'
import { TableScroll, Badge, Bar, Empty, Flash, Notice, PageHead, Person, Stat, Tag, Field, Tabs, KV, one, type SP } from '@/components/ui'
import ConfirmButton from '@/components/ConfirmButton'
import SubmitButton from '@/components/SubmitButton'
import { Icon } from '@/components/Icon'
import { addDays, fmtDate, fmtDay, fmtMinutes, mondayOf, n1, isIsoDate } from '@/lib/dates'
import { APP_ROLES, ROLE_LABEL, roleLabel, type AppRole, type Project } from '@/lib/types'
import { MILESTONE_KINDS, MILESTONE_KIND_LABEL, MILESTONE_NAME_MAX, type MilestoneKind } from '@/lib/milestones'
import { addAllocation, updateProject, addJiraMapping, addMilestone, assignMember, deleteMilestone, removeAllocation, removeJiraMapping, setProjectStatus, unassignMember, updateMilestone } from '../actions'
import { fetchProjectEffort, effortTotals, budgetSummary, fetchAllocationTotals, allocationTotals, allocationBudget } from '@/lib/project-effort'
import { EffortTable } from '@/components/ProjectOverview'
import { projectTab, projectTabHref, type ProjectTab } from '@/lib/project-workspace'
import { jiraConfigStatus } from '@/lib/integrations/jira/config'

type Member = {
  id: string
  employee_id: string
  assigned_at: string
  unassigned_at: string | null
  active: boolean
  employee: { full_name: string; department: string | null; role: AppRole; position: string | null; active: boolean; tracks_time: boolean } | null
  assigner: { full_name: string } | null
  unassigner: { full_name: string } | null
}
type Milestone = { id: string; name: string; kind: MilestoneKind; milestone_date: string }
type Candidate = { id: string; full_name: string; email: string; department: string | null; role: AppRole; position: string | null }

/** Strip characters that have meaning in PostgREST filter syntax. */
const safeSearch = (s: string) => s.trim().slice(0, 60)
const CANDIDATE_LIMIT = 25

export default async function ProjectDetail({ ctx, id, sp }: {ctx: AppContext; id: string; sp: Awaited<SP>}) {
  const { supabase, profile, org, today } = ctx
  if (!UUID_RE.test(id) || !PROJECT_DETAIL_ROLES.includes(profile.role)) notFound()

  const { data: pData } = await supabase
    .from('projects')
    .select('id, code, name, description, pm_id, start_date, deadline, planned_hours, prior_hours, status')
    .eq('id', id)
    .maybeSingle()
  const project = pData as Project | null
  if (!project) notFound()
  const role = profile.role
  // Project managers work only with their own projects.
  if (role === 'pm' && project.pm_id !== profile.id) redirect('/projects?error=' + encodeURIComponent('You can only open projects you manage.'))
  // Mirrors public.can_manage_project() (update 0008): HR and the CHRO any project, PMs their own. CEO uses the aggregate workspace only.
  const canManage = role === 'hr' || role === 'chro' || (role === 'pm' && project.pm_id === profile.id)
  const canArchive = role === 'pm' && project.pm_id === profile.id
  // Milestones (update 0018): only the project's own PM writes them (database policy can_edit_project_plan); others read.
  const canEditPlan = canArchive && project.status === 'active'
  const activeTab = projectTab(one(sp.tab) ?? (one(sp.q) || one(sp.department) || one(sp.role) ? 'team' : undefined), canManage, canArchive)
  const tabItems: {key: ProjectTab; label: string}[] = [
    {key:'overview',label:'Overview'}, {key:'team',label:'Team'}, {key:'plan',label:'Planned hours'}, {key:'milestones',label:'Milestones'},
    ...(canManage ? [{key:'jira' as const,label:'Jira mapping'}] : []), {key:'history',label:'History'},
    ...(canArchive ? [{key:'settings' as const,label:'Settings'}] : []),
  ]
  const tabHref = (tab: ProjectTab) => projectTabHref(id, tab)

  const q = safeSearch(one(sp.q) ?? '')
  const dept = (one(sp.department) ?? '').slice(0, 80)
  const roleFilter = APP_ROLES.find((r) => r === one(sp.role)) ?? ''
  const searching = Boolean(q || dept || roleFilter)
  const requestedWeek = one(sp.week) ?? ""
  const weekStart = mondayOf(isIsoDate(requestedWeek) ? requestedWeek : today)
  const weekEnd = addDays(weekStart, 6)

  const cq = supabase.rpc('project_assignment_candidates', { p_project: id, p_query: q, p_department: dept, p_role: roleFilter })

  const [memRes, hoursRes, pmRes, weekRes, candRes, deptRes, msRes, allPlans] = await Promise.all([
    supabase
      .from('project_members')
      .select('id, employee_id, assigned_at, unassigned_at, active, employee:profiles!employee_id(full_name, department, role, position, active, tracks_time), assigner:profiles!assigned_by(full_name), unassigner:profiles!unassigned_by(full_name)')
      .eq('project_id', id)
      .order('assigned_at', { ascending: false }),
    ['overview','plan'].includes(activeTab) ? supabase.rpc('project_hours') : Promise.resolve({data: [], error: null}),
    project.pm_id ? supabase.from('profiles').select('full_name, active, tracks_time').eq('id', project.pm_id).maybeSingle() : Promise.resolve({ data: null }),
    activeTab === 'overview' || activeTab === 'team' ? fetchProjectEffort(supabase, weekStart, weekEnd, id) : Promise.resolve({rows: [], error: null}),
    activeTab === 'team' && canManage && project.status === 'active' ? cq : Promise.resolve({ data: [] }),
    activeTab === 'team' && canManage ? supabase.rpc('project_candidate_departments', { p_project: id }) : Promise.resolve({ data: [] }),
    activeTab === 'milestones' ? supabase.from('project_milestones').select('id, name, kind, milestone_date').eq('project_id', id).order('milestone_date').order('name') : Promise.resolve({data:[], error:null}),
    ['overview','team','plan'].includes(activeTab) ? fetchAllocationTotals(supabase,id) : Promise.resolve({rows:[],error:null}),
  ])
  const milestones = (msRes.data ?? []) as Milestone[]

  // Planned work per person (update 0023). Row-level security keeps this to the project's managers,
  // the people planned, HR and leadership; it is hidden entirely when 0023 is not applied yet.
  type Alloc = { id: string; employee_id: string; from_date: string; to_date: string; hours_per_week: number; note: string; ended_on: string | null }
  let allocations: Alloc[] | null = null
  if (activeTab === 'plan') {
    const r = await supabase
      .from('project_allocations')
      .select('id, employee_id, from_date, to_date, hours_per_week, note, ended_on')
      .eq('project_id', id)
      .order('from_date')
    allocations = r.error ? null : ((r.data ?? []) as Alloc[])
  }
  // Jira mappings (update 0020): visible only to people who manage this project (row-level security). Hidden when 0020 is not applied.
  type JiraMap = { id: string; site_id: string; site_name: string; jira_project_key: string }
  let jiraMappings = null as JiraMap[] | null
  let jiraSites: { site_id: string; site_name: string }[] = []
  if (canManage && activeTab === 'jira') {
    const [mRes, sRes] = await Promise.all([
      supabase.from('jira_project_mappings').select('id, site_id, site_name, jira_project_key').eq('project_id', id).order('jira_project_key'),
      supabase.rpc('jira_sites_for_mapping'),
    ])
    if (!mRes.error && !sRes.error) {
      jiraMappings = (mRes.data ?? []) as JiraMap[]
      jiraSites = ((sRes.data ?? []) as { site_id: string; site_name: string }[])
    }
  }
  const jiraReady = jiraConfigStatus(process.env).ok
  const members = (memRes.data ?? []) as unknown as Member[]
  const assigned = members.filter((m) => m.active)
  const current = assigned.filter((m) => m.employee?.active && m.employee.tracks_time)
  const currentIds = new Set(assigned.map((m) => m.employee_id))
  const h = ((hoursRes.data ?? []) as { project_id: string; approved_hours: number; pending_hours: number }[]).find((x) => x.project_id === id)
  const pmName = (pmRes.data as { full_name: string } | null)?.full_name ?? null
  const effort = new Map(weekRes.rows.map((r) => [r.employee_id, r]))
  const counts = effortTotals(weekRes.rows)
  const pm = pmRes.data as { full_name: string; active: boolean; tracks_time: boolean } | null
  const planningPeople = current.map((m) => ({ id: m.employee_id, name: m.employee?.full_name ?? 'Team member' }))
  if (project.pm_id && pm?.active && pm.tracks_time && !currentIds.has(project.pm_id)) planningPeople.push({ id: project.pm_id, name: `${pm.full_name} (Project manager)` })
  const candidates = ((candRes.data ?? []) as Candidate[]).slice(0, CANDIDATE_LIMIT)
  const moreCandidates = (candRes.data?.length ?? 0) > CANDIDATE_LIMIT
  const departments = [...new Set(((deptRes.data ?? []) as { department: string }[]).map((d) => d.department))].sort()

  const budget = budgetSummary(Number(project.planned_hours), Number(project.prior_hours), Number(h?.approved_hours ?? 0), Number(h?.pending_hours ?? 0))
  const actual = budget.used
  const planned = Number(project.planned_hours)
  const fullPlan = allocationTotals(allPlans.rows)
  const planBudget = allocationBudget(planned,Number(project.prior_hours),fullPlan.planned)
  const byAllocation = new Map(allPlans.rows.map(r=>[r.allocation_id,r]))
  const planWeekLink=(date:string,tab:ProjectTab="overview") => `${tabHref(tab)}&week=${date}`
  const late = project.deadline && project.deadline < today && project.status === 'active'
  const weekTotal = counts.approved + counts.pending + counts.draft
  const qs = `?${new URLSearchParams({tab:'team', ...(q && { q }), ...(dept && { department: dept }), ...(roleFilter && { role: roleFilter }) }).toString()}`

  return (
    <>
      <PageHead
        className="project-head"
        title={`${project.code} — ${project.name}`}
        sub={<>{pmName ? `Managed by ${pmName}` : 'No project manager set'} · {project.status === 'active' ? 'Active project' : 'Archived project'}</>}
      >
        <Link className="btn" href="/projects"><Icon name="left" size={15} /> All projects</Link>
        {activeTab === 'settings' && canArchive && (
          <form action={setProjectStatus}>
            <input type="hidden" name="id" value={project.id} />
            <input type="hidden" name="return" value="detail" />
            <input type="hidden" name="status" value={project.status === 'active' ? 'archived' : 'active'} />
            <ConfirmButton
              className="btn"
              confirmClassName="btn primary"
              title={project.status === 'active' ? `Archive ${project.code}?` : `Reactivate ${project.code}?`}
              message={<p>{project.status === 'active' ? 'Nobody will be able to log new time on it, and no one can be assigned. Past hours and team history are kept; future planned work ends.' : 'Assigned team members will be able to log time again. Create new plans as needed.'}</p>}
              confirmLabel={project.status === 'active' ? 'Archive project' : 'Reactivate project'}
            >
              {project.status === 'active' ? 'Archive' : 'Reactivate'}
            </ConfirmButton>
          </form>
        )}
      </PageHead>
      <Flash ok={one(sp.ok)} error={one(sp.error)} />
      {activeTab === 'milestones' && msRes.error && <Notice kind="bad" title="Milestones could not be loaded">{/schema cache|does not exist/i.test(msRes.error.message) ? 'This needs database update 0018, which has not been applied yet. Ask your System Administrator.' : 'Refresh to try again.'}</Notice>}
      {(memRes.error || hoursRes.error) && <Notice kind="bad">Some project information could not be loaded; what is shown below may be incomplete. Refresh to try again.</Notice>}
      {project.status === 'archived' && <Notice kind="info" title="This project is archived">Nobody can log time on it or be assigned to it. The history below is kept.</Notice>}
      {!canManage && <Notice kind="info">You have read-only access to this project’s team.</Notice>}

      {(weekRes.error || (activeTab === 'team' && 'error' in candRes && candRes.error) || (activeTab === 'plan' && allocations === null) || (activeTab === 'jira' && canManage && jiraMappings === null)) && <Notice kind="bad">Some project planning or assignment data could not be loaded. Apply database update 0027 and refresh; missing values are not zero.</Notice>}
      <Tabs current={activeTab} items={tabItems.map(t => ({...t, href:tabHref(t.key), ...(t.key === 'team' && !memRes.error ? {count:assigned.length} : {}) }))}/>
      {activeTab === 'settings' && project.status === 'archived' && <Notice kind="info">Reactivate this project to edit its details.</Notice>}
      {activeTab === 'settings' && canArchive && project.status === 'active' && <section className="card mb">
        <h2 className="mb">Edit project details</h2>
          <form action={updateProject} className="form">
            <input type="hidden" name="project" value={id} />
            <div className="frow"><Field label="Project name" required><input name="name" required maxLength={120} defaultValue={project.name}/></Field>
              <Field label="Description"><textarea name="description" maxLength={1000} defaultValue={project.description}/></Field></div>
            <div className="frow"><Field label="Start date"><input name="start_date" type="date" defaultValue={project.start_date ?? ''}/></Field>
              <Field label="Deadline"><input name="deadline" type="date" defaultValue={project.deadline ?? ''}/></Field>
              <Field label="Total project budget (hours)"><input name="planned_hours" type="number" min="0" step="0.5" required defaultValue={project.planned_hours}/></Field>
              <Field label="Hours before this app"><input name="prior_hours" type="number" min="0" step="0.5" required defaultValue={project.prior_hours}/></Field></div>
            <SubmitButton pendingLabel="Saving…">Save project details</SubmitButton>
          </form>
      </section>}
      {activeTab === 'overview' && <>
      <div className="stats">
        <Stat label="Assigned employees" value={memRes.error ? "—" : current.filter(m => m.employee_id !== project.pm_id).length} sub={memRes.error ? "Team unavailable" : `Eligible · ${assigned.length - current.length} unavailable · ${members.length - assigned.length} past assignments`} href={tabHref("team")} icon="users" />
        <Stat
          label="Confirmed effort"
          value={hoursRes.error ? "—" : <>{n1(actual)}<small>h</small></>}
          sub={hoursRes.error ? "Effort unavailable" : planned ? <><span>of {n1(planned)}h budget · {budget.remaining! < 0 ? `${n1(-budget.remaining!)}h over budget` : `${n1(budget.remaining!)}h budget left`}</span><Bar value={planned ? actual / planned : 0} tone={actual > planned ? 'r' : undefined} label="Effort used" /></> : 'No plan set'}
          icon="trend"
          tone={planned && actual > planned ? 'bad' : undefined}
        />
        <Stat label="Awaiting approval" value={hoursRes.error ? "—" : <>{n1(Number(h?.pending_hours ?? 0))}<small>h</small></>} sub="Lifetime submitted hours" icon="hourglass" />
        <Stat label="Total allocated hours" value={allPlans.error ? "—" : fmtMinutes(fullPlan.planned)} sub={allPlans.error ? "Apply database update 0030 or refresh" : `${fmtMinutes(fullPlan.future)} from today onward · all plan dates`} icon="calendar" href={tabHref("plan")} />
        <Stat
          label="Deadline"
          value={project.deadline ? fmtDate(project.deadline, { day: 'numeric', month: 'short' }) : '—'}
          sub={late ? 'Overdue' : project.deadline ? fmtDate(project.deadline, { year: 'numeric' }) : 'Not set'}
          tone={late ? 'bad' : undefined}
          icon="calendar"
        />
      </div>

      <div className="pm-week-strip mb"><div><span>Weekly approved</span><b>{weekRes.error ? '—' : fmtMinutes(counts.approved)}</b></div><div><span>Weekly pending</span><b>{weekRes.error ? '—' : fmtMinutes(counts.pending)}</b></div><div><span>Draft / changes</span><b>{weekRes.error ? '—' : fmtMinutes(counts.draft)}</b></div><div><span>Total recorded this week</span><b>{weekRes.error ? '—' : fmtMinutes(weekTotal)}</b></div></div>
      <section className="card flush mb">
        <div className="ch"><div><h2>Weekly effort by person</h2><p className="muted sm">{fmtDate(weekStart)} – {fmtDate(weekEnd)}</p></div><div className="row">{role !== "pm" && project.status === "active" && <Link className="btn s" href={`/capacity?project=${id}&scope=project&view=plan&anchor=${weekStart}`}>View capacity</Link>}<Link className="btn s" href={`/reports?report=project_effort&project=${id}`}>Effort report</Link></div></div>
        <form method="get" className="row tight mb" style={{padding:12,flexWrap:"wrap"}}><input type="hidden" name="tab" value="overview"/><label htmlFor="effort-week">Choose week</label><input id="effort-week" name="week" type="date" defaultValue={weekStart} required/><button className="btn s" type="submit">Show week</button><Link className="btn s" href={planWeekLink(addDays(weekStart,-7))}>Previous week</Link><Link className="btn s" href={tabHref("overview")}>This week</Link><Link className="btn s" href={planWeekLink(addDays(weekStart,7))}>Next week</Link><b>Planned this week: {weekRes.error ? "—" : fmtMinutes(counts.planned)}</b></form><EffortTable rows={weekRes.rows} error={weekRes.error}/>
      </section>
      <section className="card project-facts mb">
        <div className="ch"><h2>Project details</h2>{canArchive && <Link className="btn s" href={tabHref('settings')}><Icon name="edit" size={14}/> Settings</Link>}</div>
        {project.description && <p className="project-description">{project.description}</p>}
        <KV items={[['Start date',project.start_date ? fmtDate(project.start_date,{day:'numeric',month:'short',year:'numeric'}) : 'Not set'],['Deadline',project.deadline ? fmtDate(project.deadline,{day:'numeric',month:'short',year:'numeric'}) : 'Not set'],['Total effort budget',planned ? `${n1(planned)}h` : 'Not set'],['Allocated (all dates)',allPlans.error ? 'Unavailable' : fmtMinutes(fullPlan.planned)],['Budget not yet allocated',allPlans.error || planBudget.unallocated===null ? '—' : planBudget.unallocated<0 ? `${fmtMinutes(-planBudget.unallocated)} over planned budget` : fmtMinutes(planBudget.unallocated)],['Remaining actual budget',hoursRes.error || budget.remaining===null ? '—' : `${n1(budget.remaining)}h`],['Hours before this app',`${n1(Number(project.prior_hours))}h`],['Project manager',pmName ?? 'Not set']]}/>
        <p className="muted sm">Fixed budget − earlier hours − allocated hours = unallocated budget. Fixed budget − earlier hours − approved hours = remaining actual budget. Do not add approved time to allocated time; they may cover the same work.</p>
      </section>
      </>}
      {activeTab === 'team' && <>
      <div className="pm-section-heading"><div><h2>Project team</h2><p className="muted sm">Assign people to allow them to log time on this project.</p></div>{canManage && project.status === 'active' && <Link className="btn primary" href="#assign-employees"><Icon name="userplus" size={16}/> Assign employees</Link>}</div>
      <div className="grid project-team-layout">
        <section className="card flush">
          <div className="ch">
            <h2>Team members <span className="muted">({assigned.length})</span></h2>
            {pmName && <span className="muted sm">Project manager: <b>{pmName}</b> (owner; can log time if time tracking is enabled and project is active)</span>}
          </div>
          {assigned.length === 0 ? (
            <Empty title="No one is assigned yet" icon="users">{canManage ? 'Use “Assign employees” to add the people who will log time on this project.' : 'The project manager has not assigned anyone yet.'}</Empty>
          ) : (
            <TableScroll label="Project team members">
              <table>
                <thead>
                  <tr>
                    <th scope="col">Employee</th>
                    <th scope="col">Department</th>
                    <th scope="col">Assigned</th>
                    <th scope="col" className="num">Planned this week</th>
                    <th scope="col" className="num">Logged this week</th>
                    {canManage && <th scope="col"><span className="sr">Actions</span></th>}
                  </tr>
                </thead>
                <tbody>
                  {assigned.map((m) => (
                    <tr key={m.id}>
                      <td><Person name={m.employee?.full_name ?? 'Unknown'} sub={m.employee ? m.employee.position ?? roleLabel(m.employee.role) : undefined} />{!current.includes(m) && <Badge label="Unavailable / no time tracking" tone="gray" />}</td>
                      <td className="sm">{m.employee?.department ?? <span className="muted">—</span>}</td>
                      <td className="sm nowrap">
                        {fmtDay(m.assigned_at, org.timezone)}
                        <div className="muted xs">{m.assigner?.full_name ? `by ${m.assigner.full_name}` : 'from earlier time entries'}</div>
                      </td>
                      <td className="num"><b>{weekRes.error ? '—' : fmtMinutes(effort.get(m.employee_id)?.planned_minutes ?? 0)}</b><div className="muted xs">{allPlans.error ? '—' : fmtMinutes(allocationTotals(allPlans.rows.filter(r=>r.employee_id===m.employee_id)).planned)} all dates</div></td>
                      <td className="num">{weekRes.error ? "—" : fmtMinutes((effort.get(m.employee_id)?.approved_minutes ?? 0) + (effort.get(m.employee_id)?.pending_minutes ?? 0) + (effort.get(m.employee_id)?.draft_minutes ?? 0))}</td>
                      {canManage && (
                        <td className="right">
                          <form action={unassignMember}>
                            <input type="hidden" name="project" value={project.id} />
                            <input type="hidden" name="employee" value={m.employee_id} />
                            <input type="hidden" name="name" value={m.employee?.full_name ?? ''} />
                            <ConfirmButton
                              className="btn s danger"
                              confirmClassName="btn danger-solid"
                              title={`Remove ${m.employee?.full_name ?? 'this person'} from ${project.code}?`}
                              message={
                                <p>
                                  They will no longer be able to log new time on this project and will be notified. Their existing time entries stay as they are, and
                                  the assignment stays in the history. Today’s and future planned work ends; you can make a new plan if they return.
                                </p>
                              }
                              confirmLabel="Unassign"
                            >
                              <Icon name="userminus" size={14} /> Unassign
                            </ConfirmButton>
                          </form>
                        </td>
                      )}
                    </tr>
                  ))}
                </tbody>
              </table>
            </TableScroll>
          )}
        </section>

        {canManage && (
          <section id="assign-employees" className="card assign-card">
            <div className="ch"><h2>Assign employees</h2></div>
            {project.status !== 'active' ? (
              <Notice kind="info">Reactivate the project to assign people.</Notice>
            ) : (
              <>
                <form method="get" className="assign-search" role="search" aria-label="Find employees">
                  <input type="hidden" name="tab" value="team"/>
                  <div className="fld">
                    <label htmlFor="as-q">Search</label>
                    <input id="as-q" name="q" defaultValue={q} placeholder="Name or email" />
                  </div>
                  <div className="frow">
                    <div className="fld">
                      <label htmlFor="as-dept">Department</label>
                      <select id="as-dept" name="department" defaultValue={dept}>
                        <option value="">All</option>
                        {departments.map((d) => <option key={d} value={d}>{d}</option>)}
                      </select>
                    </div>
                    <div className="fld">
                      <label htmlFor="as-role">Role</label>
                      <select id="as-role" name="role" defaultValue={roleFilter}>
                        <option value="">All</option>
                        {APP_ROLES.filter((r) => r !== 'ceo' && r !== 'admin').map((r) => <option key={r} value={r}>{ROLE_LABEL[r]}</option>)}
                      </select>
                    </div>
                  </div>
                  <div className="row">
                    <button className="btn" type="submit"><Icon name="search" size={15} /> Find</button>
                    {searching && <Link className="btn ghost" href={tabHref("team")}>Clear</Link>}
                  </div>
                </form>
                {'error' in candRes && candRes.error ? <Notice kind="bad">Employee search could not be loaded. Refresh to try again.</Notice> : candidates.length === 0 ? (
                  <Empty title={searching ? 'No matching employees' : 'No eligible unassigned employees'} icon="search">
                    {searching ? 'Only active people with time tracking who are not already assigned are listed.' : null}
                  </Empty>
                ) : (
                  <ul className="pick-list" aria-label="Employees you can assign">
                    {candidates.map((c) => (
                      <li key={c.id}>
                        <Person name={c.full_name} sub={[c.position ?? roleLabel(c.role), c.department].filter(Boolean).join(' · ')} />
                        <form action={assignMember}>
                          <input type="hidden" name="project" value={project.id} />
                          <input type="hidden" name="employee" value={c.id} />
                          <input type="hidden" name="name" value={c.full_name} />
                          <input type="hidden" name="qs" value={qs} />
                          <SubmitButton className="btn s primary" pendingLabel="Adding…">
                            <Icon name="userplus" size={14} /> Assign
                          </SubmitButton>
                        </form>
                      </li>
                    ))}
                  </ul>
                )}
                {moreCandidates && <p className="hint-line">Showing the first {CANDIDATE_LIMIT}. Search to narrow the list.</p>}
              </>
            )}
          </section>
        )}
      </div>

      </>}
      {activeTab === 'milestones' && <section className="card flush" aria-labelledby="ms-h">
        <div className="ch">
          <h2 id="ms-h">Milestones <span className="muted">({milestones.length})</span></h2>
          <span className="muted sm">Dated events such as a release. They are separate from the project deadline.</span>
        </div>
        {milestones.length === 0 ? (
          <Empty title="No milestones yet" icon="calendar">
            {canEditPlan ? 'Add a release or launch date below. The leave assistant uses these when someone asks for leave “after the release”; it never uses the deadline instead.' : 'Only the project manager adds milestones.'}
          </Empty>
        ) : (
          <TableScroll label="Project milestones">
            <table>
              <thead>
                <tr>
                  <th scope="col">Name</th>
                  <th scope="col">Type</th>
                  <th scope="col">Date</th>
                  {canEditPlan && <th scope="col"><span className="sr">Actions</span></th>}
                </tr>
              </thead>
              <tbody>
                {milestones.map((m) => (
                  <tr key={m.id}>
                    {canEditPlan ? (
                      <><td><b>{m.name}</b>
                        <details className="mini-details"><summary>Edit milestone</summary>
                        <form action={updateMilestone} className="row tight" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'flex-end' }}>
                          <input type="hidden" name="project" value={project.id} />
                          <input type="hidden" name="id" value={m.id} />
                          <input name="name" defaultValue={m.name} maxLength={MILESTONE_NAME_MAX} required aria-label={`Name of ${m.name}`} />
                          <select name="kind" defaultValue={m.kind} aria-label={`Type of ${m.name}`}>
                            {MILESTONE_KINDS.map((k) => <option key={k} value={k}>{MILESTONE_KIND_LABEL[k]}</option>)}
                          </select>
                          <input type="date" name="milestone_date" defaultValue={m.milestone_date} required aria-label={`Date of ${m.name}`} />
                          <SubmitButton className="btn s" pendingLabel="Saving…">Save</SubmitButton>
                        </form></details>
                      </td><td>{MILESTONE_KIND_LABEL[m.kind]}</td><td className="nowrap">{fmtDate(m.milestone_date)}</td></>
                    ) : (
                      <>
                        <td><b>{m.name}</b></td>
                        <td className="sm">{MILESTONE_KIND_LABEL[m.kind]}</td>
                        <td className="sm nowrap">{fmtDate(m.milestone_date)}</td>
                      </>
                    )}
                    {canEditPlan && (
                      <td className="right">
                        <form action={deleteMilestone}>
                          <input type="hidden" name="project" value={project.id} />
                          <input type="hidden" name="id" value={m.id} />
                          <ConfirmButton
                            className="btn s danger"
                            confirmClassName="btn danger-solid"
                            title={`Remove “${m.name}”?`}
                            message={<p>The milestone is removed. The project deadline and everyone’s leave are not affected.</p>}
                            confirmLabel="Remove milestone"
                          >
                            Remove
                          </ConfirmButton>
                        </form>
                      </td>
                    )}
                  </tr>
                ))}
              </tbody>
            </table>
          </TableScroll>
        )}
        {canEditPlan && (
          <form action={addMilestone} className="row tight" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'flex-end', padding: '12px 16px' }}>
            <input type="hidden" name="project" value={project.id} />
            <div className="fld"><label htmlFor="ms-name">Milestone name</label><input id="ms-name" name="name" maxLength={MILESTONE_NAME_MAX} required placeholder="e.g. Release 2.0" /></div>
            <div className="fld">
              <label htmlFor="ms-kind">Type</label>
              <select id="ms-kind" name="kind" defaultValue="release">
                {MILESTONE_KINDS.map((k) => <option key={k} value={k}>{MILESTONE_KIND_LABEL[k]}</option>)}
              </select>
            </div>
            <div className="fld"><label htmlFor="ms-date">Date</label><input id="ms-date" type="date" name="milestone_date" required /></div>
            <SubmitButton className="btn primary" pendingLabel="Adding…">Add milestone</SubmitButton>
          </form>
        )}
      </section>}

      {activeTab === 'plan' && <>
        <div className="pm-section-heading"><div><h2>Plan employee hours</h2><p className="muted sm">Set hours per week for a defined date range. Recorded timesheets stay separate.</p></div>{role !== 'pm' && project.status === 'active' && <Link className="btn" href={`/capacity?project=${id}&scope=project`}>Check capacity <Icon name="right" size={14}/></Link>}</div>
        {allocations === null && <Notice kind="bad">Planned work unavailable. Apply database update 0027 and refresh.</Notice>}
        {allocations !== null && (
        <section className="card flush" style={{ marginTop: 16 }} aria-labelledby="alloc-h">
          <div className="ch">
            <h2 id="alloc-h">Planned work <span className="muted">({allocations.length})</span></h2>
            <span className="muted sm">Hours a week per person. The dated allocations feed the project effort report; they never change anyone&apos;s timesheet.</span>
          </div>
          {canManage && project.status === 'active' && planningPeople.length === 0 && <div style={{padding:12}}><Notice kind="info">Assign a person with time tracking enabled before planning hours.</Notice></div>}
          {canManage && late && <div style={{padding:12}}><Notice kind="warn">The project deadline has passed. Update the deadline before creating future plans.</Notice></div>}
          {canManage && project.status === 'active' && planningPeople.length > 0 && (
            <form action={addAllocation} className="filters plan-new-form" style={{ padding: 16, paddingTop: 12 }}>
              <h3 className="mb">Add planned hours</h3>
              <input type="hidden" name="project" value={id} />
              <div className="filter-grid">
                <div className="fld">
                  <label htmlFor="al-emp">Person</label>
                  <select id="al-emp" name="employee" required defaultValue="">
                    <option value="" disabled>Choose person…</option>
                    {planningPeople.map(p => <option key={p.id} value={p.id}>{p.name}</option>)}
                  </select>
                </div>
                <div className="fld">
                  <label htmlFor="al-from">From</label>
                  <input id="al-from" type="date" name="from" required defaultValue={project.start_date && project.start_date > today ? project.start_date : today} />
                </div>
                <div className="fld">
                  <label htmlFor="al-to">To</label>
                  <input id="al-to" type="date" name="to" required defaultValue={project.deadline ?? addDays(project.start_date && project.start_date > today ? project.start_date : today, 27)} />
                </div>
                <div className="fld">
                  <label htmlFor="al-hours">Hours a week</label>
                  <input id="al-hours" type="number" name="hours" min="0.5" max="80" step="0.5" required defaultValue="8" />
                </div>
                <div className="fld">
                  <label htmlFor="al-note">Note (optional)</label>
                  <input id="al-note" type="text" name="note" maxLength={200} placeholder="e.g. API work" />
                </div>
              </div>
              <SubmitButton pendingLabel="Saving plan…"><Icon name="plus" size={15}/> Save planned hours</SubmitButton>
              <p className="muted xs" style={{ marginTop: 6 }}>
                The hours are spread over that person&apos;s own working days, so a holiday or a non-working day plans nothing.
                Approved leave is not subtracted from the plan — that is how an overallocation becomes visible.
              </p>
            </form>
          )}
          <div className="stats" style={{padding:16}}><Stat label="Fixed effort budget" value={planned ? `${n1(planned)}h` : "Not set"}/><Stat label="Total allocated" value={allPlans.error ? "—" : fmtMinutes(fullPlan.planned)} sub={allPlans.error ? "Could not load totals; apply update 0030" : "All saved plan dates"}/><Stat label="Budget not yet allocated" value={allPlans.error || planBudget.unallocated===null ? "—" : planBudget.unallocated<0 ? `${fmtMinutes(-planBudget.unallocated)} over` : fmtMinutes(planBudget.unallocated)} sub="Budget less prior hours and allocated work"/><Stat label="Remaining actual budget" value={hoursRes.error || budget.remaining===null ? "—" : n1(budget.remaining)+"h"} sub="After prior and approved hours"/></div>
          {allocations.length === 0 ? (
            <div style={{ padding: 16 }}>
              <p className="muted sm">No planned work yet. {canManage ? 'Use the form above to plan hours for an eligible team member or the project owner.' : 'The project manager has not planned hours yet.'}</p>
            </div>
          ) : (
            <TableScroll label="Planned work on this project">
              <table>
                <thead><tr><th>Person</th><th>From</th><th>To</th><th className="num">Hours / week</th><th className="num">Total allocated</th><th className="num">Avg scheduled / working day</th><th>Status / note</th>{canManage && <th><span className="sr">Actions</span></th>}</tr></thead>
                <tbody>
                  {allocations.map((a) => {
                    const m = members.find((x) => x.employee_id === a.employee_id)
                    const total = byAllocation.get(a.id)
                    return (
                      <tr key={a.id} className="alloc-row">
                        <td>{m?.employee?.full_name ?? (a.employee_id === project.pm_id ? pmName : null) ?? 'Former team member'}</td>
                        <td className="nowrap">{fmtDate(a.from_date, { day: 'numeric', month: 'short', year: 'numeric' })}</td>
                        <td className="nowrap">{fmtDate(a.to_date, { day: 'numeric', month: 'short', year: 'numeric' })}</td>
                        <td className="num">{n1(Number(a.hours_per_week))}</td>
                        <td className="num">{total ? fmtMinutes(Number(total.planned_minutes)) : "—"}{total && total.available_minutes!==null && Number(total.planned_minutes)>Number(total.available_minutes) && <div className="text-bad xs">Over available hours</div>}</td>
                        <td className="num">{total && Number(total.working_days)>0 ? `${n1(Number(total.scheduled_minutes)/Number(total.working_days)/60)}h` : "—"}</td>
                        <td><Badge label={a.ended_on ? `Ended from ${fmtDate(a.ended_on)}` : a.to_date < today ? 'Past plan' : a.from_date > today ? 'Upcoming' : 'Current plan'} tone={a.ended_on || a.to_date < today ? 'gray' : a.from_date > today ? 'blue' : 'green'}/>{a.note && <p className="muted sm">{a.note}</p>}<div className="row tight"><Link className="btn s ghost" href={planWeekLink(a.from_date)}>View week</Link>{role !== "pm" && project.status === "active" && <Link className="btn s ghost" href={`/capacity?scope=project&project=${id}&view=plan&anchor=${a.from_date}`}>Capacity</Link>}</div></td>
                        {canManage && (
                          <td className="num">
                            {!a.ended_on && a.to_date >= today && project.status === 'active' && planningPeople.some(p => p.id === a.employee_id) && <details><summary className="btn s">Edit plan</summary>
                              <form action={addAllocation} className="form">
                                <input type="hidden" name="project" value={id}/><input type="hidden" name="id" value={a.id}/><input type="hidden" name="employee" value={a.employee_id}/>
                                <Field label="From"><input type="date" name="from" required defaultValue={a.from_date}/></Field>
                                <Field label="To"><input type="date" name="to" required defaultValue={a.to_date}/></Field>
                                <Field label="Hours / week"><input type="number" name="hours" required min="0.5" max="80" step="0.5" defaultValue={a.hours_per_week}/></Field>
                                <Field label="Note"><input name="note" maxLength={200} defaultValue={a.note}/></Field>
                                <SubmitButton pendingLabel="Saving…">Save plan</SubmitButton>
                              </form>
                            </details>}
                            {!a.ended_on && a.to_date >= today && <form action={removeAllocation}>
                              <input type="hidden" name="project" value={id} />
                              <input type="hidden" name="id" value={a.id} />
                              <ConfirmButton className="btn link xs" confirmClassName="btn danger-solid"
                                title="End this planned work?"
                                message={<p>Today’s and future planned work ends. Earlier planned hours and timesheet entries stay in history.</p>}
                                confirmLabel="End plan">End plan</ConfirmButton>
                            </form>}
                          </td>
                        )}
                      </tr>
                    )
                  })}
                </tbody>
              </table>
            </TableScroll>
          )}
        </section>
      )}

      </>}
      {activeTab === 'jira' && canManage && jiraMappings === null && <Notice kind="bad">Jira mappings could not be loaded.</Notice>}
      {activeTab === 'jira' && canManage && jiraMappings !== null && (
        <section className="card flush" style={{ marginTop: 16 }} aria-labelledby="jm-h">
          <div className="ch">
            <h2 id="jm-h">Jira mapping <span className="muted">({jiraMappings.length})</span></h2>
            <span className="muted sm">Lets Jira worklogs of your team suggest this project on their timesheet. Nobody is assigned and no project is created by it.</span>
          </div>
          {jiraMappings.length === 0 ? (
            <Empty title="No Jira project mapped" icon="link">Add the Jira project key (for example PAY) and its Jira site. Employees assigned to this project then get it suggested when they import Jira work; everyone else still chooses a project themselves.</Empty>
          ) : (
            <TableScroll label="Jira project mappings">
              <table>
                <thead><tr><th scope="col">Jira project</th><th scope="col">Jira site</th><th scope="col"><span className="sr">Actions</span></th></tr></thead>
                <tbody>
                  {jiraMappings.map((m) => (
                    <tr key={m.id}>
                      <td><Tag>{m.jira_project_key}</Tag></td>
                      <td className="sm">{m.site_name || m.site_id}</td>
                      <td>
                        <form action={removeJiraMapping}>
                          <input type="hidden" name="project" value={project.id} />
                          <input type="hidden" name="id" value={m.id} />
                          <ConfirmButton
                            className="btn danger s"
                            confirmClassName="btn danger-solid"
                            title={`Remove the mapping for ${m.jira_project_key}?`}
                            message={<p>New Jira suggestions will no longer pick this project for {m.jira_project_key}. Suggestions already accepted and timesheet entries are not changed.</p>}
                            confirmLabel="Remove mapping"
                          >
                            Remove
                          </ConfirmButton>
                        </form>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </TableScroll>
          )}
          {project.status === 'archived' ? <Notice kind="info">Reactivate this project before adding mappings.</Notice> : jiraSites.length === 0 ? (
            <div style={{ padding: '12px 16px' }}>
              <Notice kind="info">{jiraReady ? 'To add a mapping, connect your own Jira account first (My Profile → Connected accounts) so its sites are known.' : 'Jira is not set up on this server yet, so mappings cannot be added.'}</Notice>
            </div>
          ) : (
            <form action={addJiraMapping} className="row tight" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'flex-end', padding: '12px 16px' }}>
              <input type="hidden" name="project" value={project.id} />
              <div className="fld">
                <label htmlFor="jm-site">Jira site</label>
                <select id="jm-site" name="site_id" defaultValue={jiraSites.length === 1 ? jiraSites[0].site_id : ''} required>
                  <option value="" disabled>Choose…</option>
                  {jiraSites.map((x) => <option key={x.site_id} value={x.site_id}>{x.site_name || x.site_id}</option>)}
                </select>
              </div>
              <div className="fld"><label htmlFor="jm-key">Jira project key</label><input id="jm-key" name="jira_key" maxLength={20} required placeholder="e.g. PAY" style={{ textTransform: 'uppercase' }} /></div>
              <SubmitButton className="btn primary" pendingLabel="Mapping…">Map Jira project</SubmitButton>
            </form>
          )}
        </section>
      )}

      {activeTab === 'history' && <section className="card flush">
        <div className="ch">
          <h2>Assignment history</h2>
          <span className="muted sm">Every assignment is kept, including people who have left the team.</span>
        </div>
        {members.length === 0 ? (
          <Empty title="No assignments yet" icon="history" />
        ) : (
          <TableScroll label="Assignment history">
            <table>
              <thead>
                <tr>
                  <th scope="col">Employee</th>
                  <th scope="col">Assigned</th>
                  <th scope="col">Unassigned</th>
                  <th scope="col">Status</th>
                </tr>
              </thead>
              <tbody>
                {members.map((m) => (
                  <tr key={m.id}>
                    <td><b>{m.employee?.full_name ?? 'Unknown'}</b>{m.employee && !m.employee.active && <div className="muted xs">Account deactivated</div>}</td>
                    <td className="sm">{fmtDay(m.assigned_at, org.timezone)} <span className="muted xs">{m.assigner?.full_name ? `by ${m.assigner.full_name}` : '(from earlier time entries)'}</span></td>
                    <td className="sm">{m.unassigned_at ? <>{fmtDay(m.unassigned_at, org.timezone)} <span className="muted xs">{m.unassigner?.full_name ? `by ${m.unassigner.full_name}` : ''}</span></> : <span className="muted">—</span>}</td>
                    <td>{m.active ? <Badge label="Current" tone="green" /> : <Badge label="Ended" tone="gray" />}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableScroll>
        )}
      </section>}
      {activeTab === 'team' && canManage && <p className="hint-line" style={{ marginTop: 10 }}>Only team members (and the project manager) can choose this project in their timesheet.</p>}
    </>
  )
}
