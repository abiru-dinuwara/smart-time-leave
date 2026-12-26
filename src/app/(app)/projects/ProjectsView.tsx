import Link from 'next/link'
import { redirect } from 'next/navigation'
import { PROJECT_SUMMARY_ROLES } from '@/lib/permissions'
import type { AppContext } from '@/lib/auth'
import { TableScroll, Badge, Bar, Empty, Field, Flash, Notice, PageHead, Tabs, Tag, one, type SP } from '@/components/ui'
import { Icon } from '@/components/Icon'
import SubmitButton from '@/components/SubmitButton'
import { addDays, fmtDate, mondayOf, n1 } from '@/lib/dates'
import type { Profile, Project } from '@/lib/types'
import { ProjectOverview } from '@/components/ProjectOverview'
import { fetchProjectEffort, fetchAllocationTotals, allocationTotals } from '@/lib/project-effort'
import { createProject } from './actions'

type Row = Pick<Project, 'id' | 'code' | 'name' | 'description' | 'pm_id' | 'deadline' | 'planned_hours' | 'prior_hours' | 'status'>

export default async function ProjectsView({ctx,sp}:{ctx:AppContext;sp:Awaited<SP>}) {
  const {supabase,profile,today}=ctx
  const role = profile.role
  if (!PROJECT_SUMMARY_ROLES.includes(role)) redirect('/')
  const canCreate = role === 'pm'
  const view = one(sp.view) === 'archived' ? 'archived' : one(sp.view) === 'all' ? 'all' : 'active'

  // Project managers see only their own projects; CEO sees aggregate summaries.
  let pq = role === 'ceo' ? supabase.rpc('executive_project_catalog').order('code') : supabase.from('projects').select('id, code, name, description, pm_id, deadline, planned_hours, prior_hours, status').order('code')
  if (role === 'pm') pq = pq.eq('pm_id', profile.id)
  if (view !== 'all') pq = pq.eq('status', view)

  const [projRes, hoursRes] = await Promise.all([pq, supabase.rpc('project_hours')])
  const allProjects = (projRes.data ?? []) as Row[]
  const query = (one(sp.q) ?? '').trim().slice(0, 100)
  const projects = query ? allProjects.filter(p => `${p.code} ${p.name} ${p.description ?? ''}`.toLowerCase().includes(query.toLowerCase())) : allProjects
  const from = mondayOf(today)
  // Detailed allocation data is loaded for PM cards only; the other roles use the appropriate summary view.
  const allPlans = role === "pm" ? await fetchAllocationTotals(supabase) : {rows:[],error:null}
  const week = role === 'pm' ? await fetchProjectEffort(supabase, from, addDays(from, 6)) : { rows: [], error: null }
  const pmIds = [...new Set(projects.map((p) => p.pm_id).filter((x): x is string => !!x))]

  // Batched: team sizes and PM names for all listed projects at once.
  const [memRes, pmNameRes] = await Promise.all([
    supabase.rpc('project_team_counts'),
    role !== 'pm' && role !== 'ceo' && pmIds.length ? supabase.from('profiles').select('id, full_name').in('id', pmIds) : Promise.resolve({ data: [] }),
  ])
  const teamSize = new Map(((memRes.data ?? []) as {project_id:string;eligible_assigned:number}[]).map(r=>[r.project_id,r.eligible_assigned]))
  const pmName = new Map(((pmNameRes.data ?? []) as Pick<Profile, 'id' | 'full_name'>[]).map((p) => [p.id, p.full_name]))
  const hours = new Map(((hoursRes.data ?? []) as { project_id: string; approved_hours: number; pending_hours: number }[]).map((h) => [h.project_id, h]))

  const sub =
    role === 'pm'
      ? 'Projects you manage. Assign the employees who can log time on each project.'
      : role === 'ceo'
        ? 'Aggregate overview of all projects. Team changes are made by the owning project manager.'
        : 'All projects. Approved timesheet hours count toward each project’s effort.'

  return (
    <>
      <PageHead title={role === "ceo" ? "Project summaries" : "Projects"} sub={sub}>{canCreate && <Link href="/projects?new=1" className="btn primary"><Icon name="plus" size={16}/> New project</Link>}</PageHead>
      <Flash ok={one(sp.ok)} error={one(sp.error)} />
      {(projRes.error || hoursRes.error || memRes.error) && <Notice kind="bad">{projRes.error ? 'Projects could not be loaded.' : 'Project hours or team counts could not be loaded. Apply database update 0027 if needed.'} Refresh to try again.</Notice>}

      {canCreate && one(sp.new) === '1' && (
        <section className="card mb">
          <div className="ch"><h2>Create project</h2><Link className="btn s ghost" href={`/projects?view=${view}`}>Cancel</Link></div>
            <form action={createProject}>
              <div className="frow">
                <Field label="Code" hint="2–10 letters/numbers, e.g. WEB" required htmlFor="np-code"><input id="np-code" name="code" required maxLength={10} style={{ textTransform: 'uppercase' }} /></Field>
                <Field label="Name" required hint="Up to 120 characters" htmlFor="np-name"><input id="np-name" name="name" maxLength={120} required /></Field>
              </div>
              <div className="frow">
                <Field label="Start date" htmlFor="np-start"><input id="np-start" type="date" name="start_date" /></Field>
                <Field label="Deadline" htmlFor="np-dl"><input id="np-dl" type="date" name="deadline" /></Field>
                <Field label="Total project budget (hours)" required hint="0 if not planned" htmlFor="np-plan"><input id="np-plan" type="number" name="planned_hours" min="0" step="0.5" defaultValue={0} required /></Field>
                <Field label="Hours spent before this app" required hint="0 if none" htmlFor="np-prior"><input id="np-prior" type="number" name="prior_hours" min="0" step="0.5" defaultValue={0} required /></Field>
              </div>
              <Field label="Description" hint="Optional, up to 1,000 characters" htmlFor="np-desc"><textarea id="np-desc" name="description" maxLength={1000} /></Field>
              <SubmitButton pendingLabel="Creating…">Create project</SubmitButton>
            </form>
        </section>
      )}

      <Tabs
        current={view}
        items={[
          { key: 'active', label: 'Active', href: '/projects' },
          { key: 'archived', label: 'Archived', href: '/projects?view=archived' },
          { key: 'all', label: 'All', href: '/projects?view=all' },
        ]}
      />

      <form method="get" className="card project-search mb" role="search" aria-label="Search projects">
        <input type="hidden" name="view" value={view}/>
        <div className="fld grow"><label htmlFor="project-search">Find a project</label><input id="project-search" name="q" defaultValue={query} placeholder="Search project name or code" maxLength={100}/></div>
        <button className="btn primary" type="submit"><Icon name="search" size={15}/> Search</button>
        {query && <Link className="btn" href={`/projects?view=${view}`}>Clear</Link>}
      </form>
      {role === 'pm' ? <>
        {allPlans.error && <Notice kind="warn">All-date allocated hours unavailable. Apply database update 0030 or refresh.</Notice>}
        {week.error && <Notice kind="bad">Weekly plans and team details are unavailable. Refresh after database update 0027.</Notice>}
        <div className="pm-section-heading"><div><h2>{view === 'all' ? 'All projects' : view === 'archived' ? 'Archived projects' : 'Active projects'} ({projects.length})</h2><p className="muted sm">Weekly hours: {fmtDate(from)} – {fmtDate(addDays(from, 6))}</p></div></div>
        {projects.length === 0 ? <section className="card"><Empty title={query ? 'No projects match your search' : 'No projects here'} icon="folder">{query ? 'Try a different name or code.' : 'Create a new project above, or switch the status filter.'}</Empty></section> :
        <div className="project-card-grid">{projects.map(p => <ProjectOverview key={p.id} project={p} today={today} teamCount={memRes.error ? null : teamSize.get(p.id) ?? 0} confirmed={hoursRes.error ? null : hours.get(p.id) ?? {approved_hours:0,pending_hours:0}} allAllocated={allPlans.error ? null : allocationTotals(allPlans.rows.filter(r=>r.project_id===p.id)).planned} rows={week.rows.filter(r => r.project_id === p.id)} effortError={week.error} showTeam showAvailability />)}</div>}
      </> :
      <section className="card flush project-list" aria-labelledby="project-list-title">
        <div className="ch">
          <h2 id="project-list-title">{view === 'all' ? 'All projects' : view === 'archived' ? 'Archived projects' : 'Active projects'}</h2>
        </div>
        {projects.length === 0 ? (
          <Empty title={query ? 'No projects match your search' : 'No projects here'} icon="folder">
            {canCreate ? 'Create a project above.' : 'Projects created by project managers will appear here.'}
          </Empty>
        ) : (
          <TableScroll label="Project list">
            <table>
              <thead>
                <tr>
                  <th scope="col">Project</th>
                  {role !== "ceo" && <th scope="col">Project manager</th>}
                  <th scope="col" className="num">Assigned</th>
                  <th scope="col" style={{ minWidth: 200 }}>Effort used</th>
                  <th scope="col">Deadline</th>
                  <th scope="col">Status</th>
                  <th scope="col"><span className="sr">Actions</span></th>
                </tr>
              </thead>
              <tbody>
                {projects.map((p) => {
                  const h = hours.get(p.id)
                  const actual = Number(p.prior_hours) + Number(h?.approved_hours ?? 0)
                  const planned = Number(p.planned_hours)
                  const ratio = planned ? actual / planned : 0
                  const late = p.deadline && p.deadline < today && p.status === 'active'
                  return (
                    <tr key={p.id}>
                      <td>
                        {role === "ceo" ? <span><b>{p.name}</b> <Tag>{p.code}</Tag></span> : <Link href={`/projects/${p.id}`} className="plink project-link"><b>{p.name}</b> <Tag>{p.code}</Tag></Link>}
                        {role !== "ceo" && p.description && <div className="muted xs clamp">{p.description}</div>}
                      </td>
                      {role !== "ceo" && <td className="sm">{p.pm_id ? pmName.get(p.pm_id) ?? '—' : <span className="muted">Not set</span>}</td>}
                      <td className="num">{memRes.error ? '—' : teamSize.get(p.id) ?? 0}</td>
                      <td className="effort-cell">
                        <div className="sm">
                          {hoursRes.error ? 'Unavailable' : <>{n1(actual)}h {planned ? `of ${n1(planned)}h budget` : '· no budget set'}</>}
                          {h && Number(h.pending_hours) > 0 ? <span className="muted"> · +{n1(Number(h.pending_hours))}h pending</span> : null}
                        </div>
                        {planned && !hoursRes.error ? <Bar value={ratio} tone={ratio > 1 ? 'r' : ratio > 0.85 ? 'a' : undefined} label={`${p.code} effort`} /> : null}
                      </td>
                      <td className="nowrap sm">
                        {p.deadline ? fmtDate(p.deadline, { day: 'numeric', month: 'short', year: 'numeric' }) : '—'}
                        {late && <> <Badge label="Overdue" tone="red" /></>}
                      </td>
                      <td><Badge label={p.status === 'active' ? 'Active' : 'Archived'} tone={p.status === 'active' ? 'green' : 'gray'} /></td>
                      <td className="right nowrap">
                        <Link className="btn s" href={role === "ceo" ? `/reports?report=executive_project_effort&project=${p.id}` : `/projects/${p.id}?tab=team`}>{role === "ceo" ? "Effort report" : "Team"}</Link>
                      </td>
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </TableScroll>
        )}
      </section>}
    </>
  )
}
