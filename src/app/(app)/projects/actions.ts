'use server'

import { nudgeQueuedPlans } from '@/lib/projects/project-replan-nudge'
import { revalidatePath } from 'next/cache'
import { requireRole } from '@/lib/access/auth'
import { UUID_RE } from '@/lib/reports/approval-records'
import { back } from '@/lib/shared/flash'
import { isIsoDate } from '@/lib/shared/dates'
import { projectTabHref } from '@/lib/projects/project-workspace'
import { MILESTONE_NAME_MAX, isMilestoneKind } from '@/lib/projects/milestones'

const text = (f: FormData, k: string) => String(f.get(k) ?? '').trim()
/** Hours: a blank box is an error, never a silent 0 (PRJ-05, update 0011). "0" is a real value. */
const hours = (v: string) => (v === '' ? NaN : Number(v))

export async function createProject(formData: FormData) {
  const { supabase, profile } = await requireRole('pm')
  const code = text(formData, 'code').toUpperCase()
  const name = text(formData, 'name')
  const start = text(formData, 'start_date')
  const deadline = text(formData, 'deadline')
  const planned = hours(text(formData, 'planned_hours'))
  const prior = hours(text(formData, 'prior_hours'))
  const description = text(formData, 'description')

  if (!/^[A-Z0-9_-]{2,10}$/.test(code)) back('/projects?new=1', 'error', 'The code must be 2–10 letters or numbers, e.g. WEB.')
  if (!name) back('/projects?new=1', 'error', 'Enter a project name.')
  if (name.length > 120) back('/projects?new=1', 'error', `The project name must be 120 characters or fewer (${name.length} entered). Nothing was saved.`)
  if (description.length > 1000) back('/projects?new=1', 'error', `The description must be 1,000 characters or fewer (${description.length} entered). Nothing was saved.`)
  if ((start && !isIsoDate(start)) || (deadline && !isIsoDate(deadline))) back('/projects?new=1', 'error', 'Check the dates.')
  if (start && deadline && deadline < start) back('/projects?new=1', 'error', 'The deadline cannot be before the start date.')
  if (!Number.isFinite(planned) || planned < 0 || !Number.isFinite(prior) || prior < 0) back('/projects?new=1', 'error', 'Enter planned hours and earlier hours as numbers (0 or more). Nothing was saved.')

  // Project managers create and own their own projects (the database enforces pm_id = you).
  const pm_id = profile.id

  const { data, error } = await supabase
    .from('projects')
    .insert({
      code,
      name,
      description,
      pm_id,
      start_date: start || null,
      deadline: deadline || null,
      planned_hours: planned,
      prior_hours: prior,
    })
    .select('id')
    .single()
  if (error) {
    // Name permission failures without misdiagnosing the exact migration.
    if (error.code === '23505') back('/projects?new=1', 'error', `A project with the code ${code} already exists. Choose a different code. Nothing was saved.`)
    if (error.code === '42501' || /row-level security/i.test(error.message)) {
      back('/projects?new=1', 'error', 'The project could not be created: the database did not allow it for your account. Ask your System Administrator to confirm your active Project Manager role and that database update 0029 has been applied. Nothing was saved.')
    }
    back('/projects?new=1', 'error', error.message)
  }
  if (!data) back('/projects?new=1', 'error', 'The project could not be confirmed after saving. Refresh the Projects page before trying again.')
  revalidatePath('/', 'layout')
  back(projectTabHref((data as { id: string }).id, 'team'), 'ok', `Project ${code} created. Assign employees to automatically schedule the fixed project budget.`)
}

/** Edit the lifetime estimate and dates of an owned active project. */
export async function updateProject(formData: FormData) {
  const { supabase, profile } = await requireRole('pm')
  const id = text(formData, 'project')
  if (!UUID_RE.test(id)) back('/projects', 'error', 'Invalid project.')
  const ret = projectTabHref(id, "settings")
  const name = text(formData, 'name')
  const description = text(formData, 'description')
  const start = text(formData, 'start_date')
  const deadline = text(formData, 'deadline')
  const planned = hours(text(formData, 'planned_hours'))
  const prior = hours(text(formData, 'prior_hours'))
  if (!name || name.length > 120 || description.length > 1000) back(ret, 'error', 'Check the project name (1–120 characters) and description (up to 1,000 characters).')
  if ((start && !isIsoDate(start)) || (deadline && !isIsoDate(deadline)) || (start && deadline && deadline < start)) back(ret, 'error', 'Check the start date and deadline.')
  if (!Number.isFinite(planned) || planned < 0 || !Number.isFinite(prior) || prior < 0) back(ret, 'error', 'Enter non-negative planned and earlier hours.')
  const { data, error } = await supabase.from('projects').update({
    name, description, start_date: start || null, deadline: deadline || null, planned_hours: planned, prior_hours: prior
  }).eq('id', id).eq('pm_id', profile.id).eq('status', 'active').select('id')
  if (error) back(ret, 'error', error.message)
  if (!data?.length) back(ret, 'error', 'Only the owner can edit an active project.')
  nudgeQueuedPlans()
  revalidatePath('/', 'layout')
  back(ret, 'ok', 'Project details updated and future planned hours rebalanced. Existing time entries are unchanged.')
}

export async function setProjectStatus(formData: FormData) {
  const { supabase } = await requireRole('pm')
  const id = text(formData, 'id')
  const ret = text(formData, 'return') === 'detail' ? projectTabHref(id, 'settings') : '/projects'
  if (!UUID_RE.test(id)) back('/projects', 'error', 'Invalid project.')
  // PRJ-06 / BUG-FM-04: only the two real statuses; anything else is refused, not mapped to "active"
  const status = text(formData, 'status')
  if (status !== 'archived' && status !== 'active') back(ret, 'error', 'Invalid project status. Nothing was changed.')
  const { data, error } = await supabase.from('projects').update({ status }).eq('id', id).select('id')
  if (error) back(ret, 'error', error.message)
  if (!data?.length) back(ret, 'error', 'Only the project manager who owns this project can change it.')
  nudgeQueuedPlans()
  revalidatePath('/', 'layout')
  back(ret, 'ok', status === 'archived' ? 'Project archived. It no longer appears in timesheets; past hours are kept and future allocations ended.' : 'Project reactivated. Future planned hours have been rebalanced.')
}

/**
 * Assign / unassign a team member. Permission (own project for PMs; any project for
 * HR and the CHRO), duplicates, inactive people and archived projects are all
 * checked by the database functions — the browser's values are never trusted.
 */
export async function assignMember(formData: FormData) {
  const { supabase } = await requireRole('pm', 'hr', 'chro')
  const project = text(formData, 'project')
  const employee = text(formData, 'employee')
  const filters = new URLSearchParams(text(formData, 'qs'))
  const safe = new URLSearchParams({tab:'team'})
  for (const k of ['q','department','role']) {
    const value = filters.get(k)
    if (value) safe.set(k,value)
  }
  const ret = `/projects/${project}?${safe.toString()}`
  if (!UUID_RE.test(project) || !UUID_RE.test(employee)) back('/projects', 'error', 'Invalid request.')
  const { error } = await supabase.rpc('assign_project_member', { p_project: project, p_employee: employee })
  if (error) back(ret, 'error', error.message)
  nudgeQueuedPlans()
  revalidatePath('/', 'layout')
  back(ret, 'ok', `${text(formData, 'name') || 'Employee'} was added and notified. Future planned hours have been rebalanced.`)
}

export async function unassignMember(formData: FormData) {
  const { supabase } = await requireRole('pm', 'hr', 'chro')
  const project = text(formData, 'project')
  const employee = text(formData, 'employee')
  const ret = projectTabHref(project, "team")
  if (!UUID_RE.test(project) || !UUID_RE.test(employee)) back('/projects', 'error', 'Invalid request.')
  const { error } = await supabase.rpc('unassign_project_member', { p_project: project, p_employee: employee })
  if (error) back(ret, 'error', error.message)
  nudgeQueuedPlans()
  revalidatePath('/', 'layout')
  back(ret, 'ok', `${text(formData, 'name') || 'Employee'} was removed from the team. Their past time entries are unchanged. Future planned hours have been rebalanced for the remaining team.`)
}

/* ------------------------------------------------------------------ */
/* Project milestones (update 0018): releases, launches, go-lives …    */
/* A milestone is a real dated event a project manager entered. It is   */
/* separate from the project deadline, and the leave assistant never    */
/* turns one into the other. Only the project's own PM can change them; */
/* the database enforces it (row-level security + trigger), these       */
/* actions only validate input and say what happened.                   */
/* ------------------------------------------------------------------ */

function readMilestone(formData: FormData, ret: string) {
  const name = text(formData, 'name').replace(/\s+/g, ' ')
  const kind = text(formData, 'kind')
  const date = text(formData, 'milestone_date')
  if (!name) back(ret, 'error', 'Enter a milestone name, for example "Release 2.0". Nothing was saved.')
  if (name.length > MILESTONE_NAME_MAX) back(ret, 'error', `The milestone name must be ${MILESTONE_NAME_MAX} characters or fewer (${name.length} entered). Nothing was saved.`)
  if (!isMilestoneKind(kind)) back(ret, 'error', 'Choose the type of milestone. Nothing was saved.')
  if (!isIsoDate(date) || date < '2000-01-01' || date > '2100-12-31') back(ret, 'error', 'Enter a valid milestone date. Nothing was saved.')
  return { name, kind, milestone_date: date }
}

export async function addMilestone(formData: FormData) {
  const { supabase } = await requireRole('pm')
  const project = text(formData, 'project')
  const ret = projectTabHref(project, "milestones")
  if (!UUID_RE.test(project)) back('/projects', 'error', 'Invalid project.')
  const m = readMilestone(formData, ret)
  const { error } = await supabase.from('project_milestones').insert({ project_id: project, ...m })
  if (error) {
    if (error.code === '23505') back(ret, 'error', 'This project already has a milestone of that type with that name. Nothing was saved.')
    if (error.code === '42501' || /row-level security/i.test(error.message)) back(ret, 'error', 'Only the project manager who owns this project can add milestones. Nothing was saved.')
    back(ret, 'error', error.message)
  }
  revalidatePath('/', 'layout')
  back(ret, 'ok', `Milestone "${m.name}" saved. The leave assistant can now count from it.`)
}

export async function updateMilestone(formData: FormData) {
  const { supabase } = await requireRole('pm')
  const project = text(formData, 'project')
  const id = text(formData, 'id')
  const ret = projectTabHref(project, "milestones")
  if (!UUID_RE.test(project) || !UUID_RE.test(id)) back('/projects', 'error', 'Invalid request.')
  const m = readMilestone(formData, ret)
  const { data, error } = await supabase.from('project_milestones').update(m).eq('id', id).eq('project_id', project).select('id')
  if (error) {
    if (error.code === '23505') back(ret, 'error', 'This project already has a milestone of that type with that name. Nothing was changed.')
    back(ret, 'error', error.message)
  }
  if (!data?.length) back(ret, 'error', 'Only the project manager who owns this project can change its milestones, and the milestone must still exist. Nothing was changed.')
  revalidatePath('/', 'layout')
  back(ret, 'ok', `Milestone "${m.name}" updated.`)
}

export async function deleteMilestone(formData: FormData) {
  const { supabase } = await requireRole('pm')
  const project = text(formData, 'project')
  const id = text(formData, 'id')
  const ret = projectTabHref(project, "milestones")
  if (!UUID_RE.test(project) || !UUID_RE.test(id)) back('/projects', 'error', 'Invalid request.')
  const { data, error } = await supabase.from('project_milestones').delete().eq('id', id).eq('project_id', project).select('id')
  if (error) back(ret, 'error', error.message)
  if (!data?.length) back(ret, 'error', 'Only the project manager who owns this project can remove its milestones, and the milestone must still exist. Nothing was changed.')
  revalidatePath('/', 'layout')
  back(ret, 'ok', 'Milestone removed. The project deadline is not affected.')
}

// ---------------------------------------------------------------------------
// Jira project mappings (update 0020)
// ---------------------------------------------------------------------------

/** The database function is the authority (it checks can_manage_project and the site again); this only words its answer. */
function mappingMessage(message: string): string {
  const tagged = message.match(/JIRA_MAPPING_[A-Z]+:\s*([\s\S]*)$/)
  return tagged ? tagged[1] : message
}

/** Map a Jira project (of one Jira site) to an internal project the signed-in person manages. */
export async function addJiraMapping(formData: FormData) {
  const { supabase } = await requireRole('pm', 'hr', 'chro')
  const project = text(formData, 'project')
  const site = text(formData, 'site_id')
  const key = text(formData, 'jira_key').toUpperCase()
  const ret = projectTabHref(project, "jira")
  if (!UUID_RE.test(project)) back('/projects', 'error', 'Invalid request.')
  if (!site || site.length > 100) back(ret, 'error', 'Choose the Jira site.')
  if (!/^[A-Z][A-Z0-9_]{1,19}$/.test(key)) back(ret, 'error', 'Enter the Jira project KEY (letters and digits, for example PAY).')
  const { error } = await supabase.rpc('set_jira_project_mapping', { p_project: project, p_site: site, p_key: key })
  if (error) back(ret, 'error', mappingMessage(error.message))
  revalidatePath('/', 'layout')
  back(ret, 'ok', `Jira project ${key} is now mapped to this project. Suggestions from Jira use it when the person is assigned to the project.`)
}

export async function removeJiraMapping(formData: FormData) {
  const { supabase } = await requireRole('pm', 'hr', 'chro')
  const project = text(formData, 'project')
  const id = text(formData, 'id')
  const ret = projectTabHref(project, "jira")
  if (!UUID_RE.test(project) || !UUID_RE.test(id)) back('/projects', 'error', 'Invalid request.')
  const { data, error } = await supabase.rpc('remove_jira_project_mapping', { p_id: id })
  if (error) back(ret, 'error', mappingMessage(error.message))
  revalidatePath('/', 'layout')
  back(ret, data ? 'ok' : 'error', data ? 'Jira mapping removed. Suggestions already accepted and timesheet entries are not affected.' : 'That mapping no longer exists.')
}

/** Optional limit for the automatic fixed-budget scheduler; assignment itself needs no hours. */
export async function addAllocation(formData: FormData) {
  const { supabase } = await requireRole('pm', 'hr', 'chro')
  const project = text(formData, 'project')
  const employee = text(formData, 'employee')
  const from = text(formData, 'from')
  const to = text(formData, 'to')
  const reset = text(formData, 'reset') === '1'
  const weeklyHours = hours(text(formData, 'hours'))
  const ret = projectTabHref(project, 'plan')
  if (!UUID_RE.test(project) || !UUID_RE.test(employee)) back('/projects', 'error', 'Invalid request.')
  if ((from && !isIsoDate(from)) || (to && !isIsoDate(to)) || (from && to && to < from)) back(ret, 'error', 'Check the optional planning dates.')
  if (!reset && (!Number.isFinite(weeklyHours) || weeklyHours < 0 || weeklyHours > 80 || weeklyHours * 2 % 1 !== 0)) back(ret, 'error', 'Weekly hours must be 0–80 in half-hour steps. Use 0 to pause planning for this person.')
  const { error } = await supabase.rpc('set_project_plan_preference', {
    p_project: project, p_employee: employee, p_hours: reset ? null : weeklyHours,
    p_from: reset ? null : from || null, p_to: reset ? null : to || null, p_note: text(formData, 'note').slice(0,200)
  })
  if (error) back(ret, 'error', allocationMessage(error.message))
  nudgeQueuedPlans()
  revalidatePath('/', 'layout')
  back(ret, 'ok', reset ? 'Working schedule restored. Future hours rebalanced.' : 'Weekly planning limit saved. The fixed project budget has been rebalanced across the team.')
}

export async function rebuildProjectPlan(formData: FormData) {
  const {supabase} = await requireRole('pm','hr','chro')
  const project = text(formData,'project')
  if (!UUID_RE.test(project)) back('/projects','error','Invalid project.')
  const ret=projectTabHref(project,'plan')
  const {error}=await supabase.rpc('rebalance_project_plan',{p_project:project})
  if (error) back(ret,'error',allocationMessage(error.message))
  nudgeQueuedPlans()
  revalidatePath('/','layout')
  back(ret,'ok','Future planned hours refreshed from the team’s working schedules. Fixed budget and recorded timesheets are unchanged.')
}

function allocationMessage(message: string): string {
  if (/ALLOCATION_OVERLAP/.test(message)) return message.replace(/^.*ALLOCATION_OVERLAP:\s*/, '')
  if (/ALLOCATION_NOT_MEMBER/.test(message)) return 'Add the person to the project team first, then plan their hours.'
  if (/ALLOCATION_NOT_EMPLOYEE/.test(message)) return 'That person does not keep a timesheet, so no hours can be planned for them.'
  if (/could not find the function|does not exist|PGRST202/i.test(message)) {
    return 'Automatic planning needs database update 0031. Ask whoever manages the database to apply it.'
  }
  if (/only plan work on projects you manage/i.test(message)) return 'You can only plan work on projects you manage.'
  if (/two years|between 0.5 and 80|last day|Reactivate|Plan dates|no longer exists/i.test(message)) return message
  return 'That planned work could not be saved. Please try again.'
}
