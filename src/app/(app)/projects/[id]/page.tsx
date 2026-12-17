import Link from 'next/link'
import { notFound, redirect } from 'next/navigation'
import { requireRole } from '@/lib/auth'
import { UUID_RE } from '@/lib/approval-records'
import { TableScroll, Badge, Bar, Empty, Flash, Notice, PageHead, Person, Stat, Tag, one, type SP } from '@/components/ui'
import ConfirmButton from '@/components/ConfirmButton'
import SubmitButton from '@/components/SubmitButton'
import { Icon } from '@/components/Icon'
import { addDays, entryMinutes, fmtDate, fmtDay, fmtMinutes, mondayOf, n1 } from '@/lib/dates'
import { APP_ROLES, ROLE_LABEL, roleLabel, type AppRole, type Project } from '@/lib/types'
import { MILESTONE_KINDS, MILESTONE_KIND_LABEL, MILESTONE_NAME_MAX, type MilestoneKind } from '@/lib/milestones'
import { addAllocation, addJiraMapping, addMilestone, assignMember, deleteMilestone, removeAllocation, removeJiraMapping, setProjectStatus, unassignMember, updateMilestone } from '../actions'
import { jiraConfigStatus } from '@/lib/integrations/jira/config'

export const metadata = { title: 'Project team' }

type Member = {
  id: string
  employee_id: string
  assigned_at: string
  unassigned_at: string | null
  active: boolean
  employee: { full_name: string; department: string | null; role: AppRole; position: string | null; active: boolean } | null
  assigner: { full_name: string } | null
  unassigner: { full_name: string } | null
}
type Milestone = { id: string; name: string; kind: MilestoneKind; milestone_date: string }
type Candidate = { id: string; full_name: string; email: string; department: string | null; role: AppRole; position: string | null }

/** Strip characters that have meaning in PostgREST filter syntax. */
const safeSearch = (s: string) => s.replace(/[,()*%\\:"']/g, ' ').trim().slice(0, 60)
const CANDIDATE_LIMIT = 25

export default async function ProjectDetailPage({ params, searchParams }: { params: Promise<{ id: string }>; searchParams: SP }) {
  const { supabase, profile, org, today } = await requireRole('pm', 'hr', 'chro', 'ceo')
  const { id } = await params
  const sp = await searchParams
  if (!UUID_RE.test(id)) notFound()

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
  // Mirrors public.can_manage_project() (update 0008): HR and the CHRO any project, PMs their own. CEO: read-only.
  const canManage = role === 'hr' || role === 'chro' || (role === 'pm' && project.pm_id === profile.id)
  const canArchive = role === 'pm' && project.pm_id === profile.id
  // Milestones (update 0018): only the project's own PM writes them (database policy can_edit_project_plan); others read.
  const canEditPlan = canArchive && project.status === 'active'

  const q = safeSearch(one(sp.q) ?? '')
  const dept = (one(sp.department) ?? '').slice(0, 80)
  const roleFilter = APP_ROLES.find((r) => r === one(sp.role)) ?? ''
  const searching = Boolean(q || dept || roleFilter)
  const weekStart = mondayOf(today)
  const weekEnd = addDays(weekStart, 6)

  let cq = supabase.from('profiles').select('id, full_name, email, department, role, position').eq('active', true).not('role', 'in', '(ceo,admin)').order('full_name').limit(CANDIDATE_LIMIT * 3)
  // values are double-quoted so dots in e-mail addresses are safe in PostgREST filter syntax
  if (q) cq = cq.or(`full_name.ilike."%${q}%",email.ilike."%${q}%"`)
  if (dept) cq = cq.eq('department', dept)
  if (roleFilter) cq = cq.eq('role', roleFilter)

  const [memRes, hoursRes, pmRes, weekRes, candRes, deptRes, msRes] = await Promise.all([
    supabase
      .from('project_members')
      .select('id, employee_id, assigned_at, unassigned_at, active, employee:profiles!employee_id(full_name, department, role, position, active), assigner:profiles!assigned_by(full_name), unassigner:profiles!unassigned_by(full_name)')
      .eq('project_id', id)
      .order('assigned_at', { ascending: false }),
    supabase.rpc('project_hours'),
    project.pm_id ? supabase.from('profiles').select('full_name').eq('id', project.pm_id).maybeSingle() : Promise.resolve({ data: null }),
    supabase.from('time_entries').select('user_id, start_time, end_time, break_min').eq('project_id', id).gte('work_date', weekStart).lte('work_date', weekEnd),
    canManage && project.status === 'active' ? cq : Promise.resolve({ data: [] }),
    canManage ? supabase.from('profiles').select('department').eq('active', true).not('department', 'is', null) : Promise.resolve({ data: [] }),
    supabase.from('project_milestones').select('id, name, kind, milestone_date').eq('project_id', id).order('milestone_date').order('name'),
  ])
  const milestones = (msRes.data ?? []) as Milestone[]

  // Planned work per person (update 0023). Row-level security keeps this to the project's managers,
  // the people planned, HR and leadership; it is hidden entirely when 0023 is not applied yet.
  type Alloc = { id: string; employee_id: string; from_date: string; to_date: string; hours_per_week: number; note: string }
  let allocations: Alloc[] | null = null
  {
    const r = await supabase
      .from('project_allocations')
      .select('id, employee_id, from_date, to_date, hours_per_week, note')
      .eq('project_id', id)
      .order('from_date')
    allocations = r.error ? null : ((r.data ?? []) as Alloc[])
  }
  // Jira mappings (update 0020): visible only to people who manage this project (row-level security). Hidden when 0020 is not applied.
  type JiraMap = { id: string; site_id: string; site_name: string; jira_project_key: string }
  let jiraMappings = null as JiraMap[] | null
  let jiraSites: { site_id: string; site_name: string }[] = []
  if (canManage) {
    const [mRes, sRes] = await Promise.all([
      supabase.from('jira_project_mappings').select('id, site_id, site_name, jira_project_key').eq('project_id', id).order('jira_project_key'),
      supabase.rpc('jira_sites_for_mapping'),
    ])
    if (!mRes.error) {
      jiraMappings = (mRes.data ?? []) as JiraMap[]
      jiraSites = ((sRes.data ?? []) as { site_id: string; site_name: string }[])
    }
  }
  const jiraReady = jiraConfigStatus(process.env).ok
  const members = (memRes.data ?? []) as unknown as Member[]
  const current = members.filter((m) => m.active)
  const currentIds = new Set(current.map((m) => m.employee_id))
  const h = ((hoursRes.data ?? []) as { project_id: string; approved_hours: number; pending_hours: number }[]).find((x) => x.project_id === id)
  const pmName = (pmRes.data as { full_name: string } | null)?.full_name ?? null
  const weekly = new Map<string, number>()
  for (const e of (weekRes.data ?? []) as { user_id: string; start_time: string; end_time: string; break_min: number }[])
    weekly.set(e.user_id, (weekly.get(e.user_id) ?? 0) + entryMinutes(e))
  const candidates = ((candRes.data ?? []) as Candidate[]).filter((c) => !currentIds.has(c.id)).slice(0, CANDIDATE_LIMIT)
  const departments = [...new Set(((deptRes.data ?? []) as { department: string }[]).map((d) => d.department))].sort()

  const actual = Number(project.prior_hours) + Number(h?.approved_hours ?? 0)
  const planned = Number(project.planned_hours)
  const late = project.deadline && project.deadline < today && project.status === 'active'
  const weekTotal = [...weekly.values()].reduce((a, b) => a + b, 0)
  const qs = searching ? `?${new URLSearchParams({ ...(q && { q }), ...(dept && { department: dept }), ...(roleFilter && { role: roleFilter }) }).toString()}` : ''

  return (
    <>
      <PageHead
        className="project-head"
        title={`${project.code} — ${project.name}`}
        sub={project.description || (pmName ? `Managed by ${pmName}` : 'No project manager set')}
      >
        <Link className="btn" href="/projects"><Icon name="left" size={15} /> All projects</Link>
        {canArchive && (
          <form action={setProjectStatus}>
            <input type="hidden" name="id" value={project.id} />
            <input type="hidden" name="return" value="detail" />
            <input type="hidden" name="status" value={project.status === 'active' ? 'archived' : 'active'} />
            <ConfirmButton
              className="btn"
              confirmClassName="btn primary"
              title={project.status === 'active' ? `Archive ${project.code}?` : `Reactivate ${project.code}?`}
              message={<p>{project.status === 'active' ? 'Nobody will be able to log new time on it, and no one can be assigned. Past hours and team history are kept.' : 'Assigned team members will be able to log time on it again.'}</p>}
              confirmLabel={project.status === 'active' ? 'Archive project' : 'Reactivate project'}
            >
              {project.status === 'active' ? 'Archive' : 'Reactivate'}
            </ConfirmButton>
          </form>
        )}
      </PageHead>
      <Flash ok={one(sp.ok)} error={one(sp.error)} />
      {msRes.error && <Notice kind="bad" title="Milestones could not be loaded">{/schema cache|does not exist/i.test(msRes.error.message) ? 'This needs database update 0018, which has not been applied yet. Ask your System Administrator.' : 'Refresh to try again.'}</Notice>}
      {(memRes.error || hoursRes.error) && <Notice kind="bad">Some project information could not be loaded; what is shown below may be incomplete. Refresh to try again.</Notice>}
      {project.status === 'archived' && <Notice kind="info" title="This project is archived">Nobody can log time on it or be assigned to it. The history below is kept.</Notice>}
      {!canManage && <Notice kind="info">You have read-only access to this project’s team.</Notice>}

      <div className="stats">
        <Stat label="Team size" value={current.length} sub={`${members.length - current.length} past assignment${members.length - current.length === 1 ? '' : 's'}`} icon="users" />
        <Stat
          label="Effort (approved)"
          value={<>{n1(actual)}<small>h</small></>}
          sub={planned ? <><span>of {n1(planned)}h planned</span><Bar value={planned ? actual / planned : 0} tone={actual > planned ? 'r' : undefined} label="Effort used" /></> : 'No plan set'}
          icon="trend"
          tone={planned && actual > planned ? 'bad' : undefined}
        />
        <Stat label="Awaiting approval" value={<>{n1(Number(h?.pending_hours ?? 0))}<small>h</small></>} sub="submitted, not yet approved" icon="hourglass" />
        <Stat label="This week" value={fmtMinutes(weekTotal)} sub="logged on this project" icon="clock" />
        <Stat
          label="Deadline"
          value={project.deadline ? fmtDate(project.deadline, { day: 'numeric', month: 'short' }) : '—'}
          sub={late ? 'Overdue' : project.deadline ? fmtDate(project.deadline, { year: 'numeric' }) : 'Not set'}
          tone={late ? 'bad' : undefined}
          icon="calendar"
        />
      </div>

      <div className={`grid${canManage ? ' gmain' : ''}`}>
        <section className="card flush">
          <div className="ch">
            <h2>Team members <span className="muted">({current.length})</span></h2>
            {pmName && <span className="muted sm">Project manager: <b>{pmName}</b> (can always log time)</span>}
          </div>
          {current.length === 0 ? (
            <Empty title="No one is assigned yet" icon="users">{canManage ? 'Use “Assign employees” to add the people who will log time on this project.' : 'The project manager has not assigned anyone yet.'}</Empty>
          ) : (
            <TableScroll label="Project team members">
              <table>
                <thead>
                  <tr>
                    <th scope="col">Employee</th>
                    <th scope="col">Department</th>
                    <th scope="col">Assigned</th>
                    <th scope="col" className="num">This week</th>
                    {canManage && <th scope="col"><span className="sr">Actions</span></th>}
                  </tr>
                </thead>
                <tbody>
                  {current.map((m) => (
                    <tr key={m.id}>
                      <td><Person name={m.employee?.full_name ?? 'Unknown'} sub={m.employee ? m.employee.position ?? roleLabel(m.employee.role) : undefined} /></td>
                      <td className="sm">{m.employee?.department ?? <span className="muted">—</span>}</td>
                      <td className="sm nowrap">
                        {fmtDay(m.assigned_at, org.timezone)}
                        <div className="muted xs">{m.assigner?.full_name ? `by ${m.assigner.full_name}` : 'from earlier time entries'}</div>
                      </td>
                      <td className="num">{fmtMinutes(weekly.get(m.employee_id) ?? 0)}</td>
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
                                  the assignment stays in the history.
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
          <section className="card assign-card">
            <div className="ch"><h2>Assign employees</h2></div>
            {project.status !== 'active' ? (
              <Notice kind="info">Reactivate the project to assign people.</Notice>
            ) : (
              <>
                <form method="get" className="assign-search" role="search" aria-label="Find employees">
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
                    {searching && <Link className="btn ghost" href={`/projects/${project.id}`}>Clear</Link>}
                  </div>
                </form>
                {candidates.length === 0 ? (
                  <Empty title={searching ? 'No matching employees' : 'Everyone is already on the team'} icon="search">
                    {searching ? 'Only active employees who are not on the team are listed.' : null}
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
                {candidates.length === CANDIDATE_LIMIT && <p className="hint-line">Showing the first {CANDIDATE_LIMIT}. Search to narrow the list.</p>}
              </>
            )}
          </section>
        )}
      </div>

      <section className="card flush" style={{ marginTop: 16 }} aria-labelledby="ms-h">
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
                      <td colSpan={3}>
                        <form action={updateMilestone} className="row tight" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'flex-end' }}>
                          <input type="hidden" name="project" value={project.id} />
                          <input type="hidden" name="id" value={m.id} />
                          <input name="name" defaultValue={m.name} maxLength={MILESTONE_NAME_MAX} required aria-label={`Name of ${m.name}`} />
                          <select name="kind" defaultValue={m.kind} aria-label={`Type of ${m.name}`}>
                            {MILESTONE_KINDS.map((k) => <option key={k} value={k}>{MILESTONE_KIND_LABEL[k]}</option>)}
                          </select>
                          <input type="date" name="milestone_date" defaultValue={m.milestone_date} required aria-label={`Date of ${m.name}`} />
                          <SubmitButton className="btn s" pendingLabel="Saving…">Save</SubmitButton>
                        </form>
                      </td>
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
      </section>

      {allocations !== null && (
        <section className="card flush" style={{ marginTop: 16 }} aria-labelledby="alloc-h">
          <div className="ch">
            <h2 id="alloc-h">Planned work <span className="muted">({allocations.length})</span></h2>
            <span className="muted sm">Hours a week per person. This is what the <Link href="/capacity">capacity plan</Link> counts as planned; it never changes anyone&apos;s timesheet.</span>
          </div>
          {allocations.length === 0 ? (
            <div style={{ padding: 16 }}>
              <p className="muted sm">No planned work yet. {canManage ? 'Add a person below to see them in the capacity plan.' : 'The project manager has not planned hours yet.'}</p>
            </div>
          ) : (
            <TableScroll label="Planned work on this project">
              <table>
                <thead><tr><th>Person</th><th>From</th><th>To</th><th className="num">Hours / week</th><th>Note</th>{canManage && <th />}</tr></thead>
                <tbody>
                  {allocations.map((a) => {
                    const m = members.find((x) => x.employee_id === a.employee_id)
                    return (
                      <tr key={a.id} className="alloc-row">
                        <td>{m?.employee?.full_name ?? 'Former team member'}</td>
                        <td className="nowrap">{fmtDate(a.from_date, { day: 'numeric', month: 'short', year: 'numeric' })}</td>
                        <td className="nowrap">{fmtDate(a.to_date, { day: 'numeric', month: 'short', year: 'numeric' })}</td>
                        <td className="num">{n1(Number(a.hours_per_week))}</td>
                        <td>{a.note || <span className="muted">—</span>}</td>
                        {canManage && (
                          <td className="num">
                            <form action={removeAllocation}>
                              <input type="hidden" name="project" value={id} />
                              <input type="hidden" name="id" value={a.id} />
                              <ConfirmButton className="btn link xs" confirmClassName="btn danger-solid"
                                title="Remove this planned work?"
                                message={<p>The capacity plan stops counting these hours. Nobody is unassigned and no timesheet changes.</p>}
                                confirmLabel="Remove">Remove</ConfirmButton>
                            </form>
                          </td>
                        )}
                      </tr>
                    )
                  })}
                </tbody>
              </table>
            </TableScroll>
          )}
          {canManage && project.status === 'active' && (
            <form action={addAllocation} className="filters" style={{ padding: 16, paddingTop: 12 }}>
              <input type="hidden" name="project" value={id} />
              <div className="filter-grid">
                <div className="fld">
                  <label htmlFor="al-emp">Person</label>
                  <select id="al-emp" name="employee" required defaultValue="">
                    <option value="" disabled>Choose a team member…</option>
                    {members.map((m) => <option key={m.employee_id} value={m.employee_id}>{m.employee?.full_name ?? 'Team member'}</option>)}
                  </select>
                </div>
                <div className="fld">
                  <label htmlFor="al-from">From</label>
                  <input id="al-from" type="date" name="from" required defaultValue={project.start_date && project.start_date > today ? project.start_date : today} />
                </div>
                <div className="fld">
                  <label htmlFor="al-to">To</label>
                  <input id="al-to" type="date" name="to" required defaultValue={project.deadline ?? addDays(today, 27)} />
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
              <button className="btn primary" type="submit"><Icon name="plus" size={15} /> Plan this work</button>
              <p className="muted xs" style={{ marginTop: 6 }}>
                The hours are spread over that person&apos;s own working days, so a holiday or a non-working day plans nothing.
                Approved leave is not subtracted from the plan — that is how an overallocation becomes visible.
              </p>
            </form>
          )}
        </section>
      )}

      {canManage && jiraMappings !== null && (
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
          {jiraSites.length === 0 ? (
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

      <section className="card flush" style={{ marginTop: 16 }}>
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
      </section>
      {canManage && <p className="hint-line" style={{ marginTop: 10 }}><Tag>Tip</Tag> Only team members (and the project manager) can choose this project in their timesheet.</p>}
    </>
  )
}
