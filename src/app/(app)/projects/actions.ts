'use server'

import { revalidatePath } from 'next/cache'
import { requireRole } from '@/lib/auth'
import { UUID_RE } from '@/lib/approval-records'
import { back } from '@/lib/flash'
import { parseProjectDetails } from '@/lib/project-form'

const text = (f: FormData, k: string) => String(f.get(k) ?? '').trim()

export async function createProject(formData: FormData) {
  const { supabase, profile } = await requireRole('pm')
  const code = text(formData, 'code').toUpperCase()
  if (!/^[A-Z0-9_-]{2,10}$/.test(code)) back('/projects', 'error', 'The code must be 2–10 letters or numbers, e.g. WEB.')
  const parsed = parseProjectDetails(formData)
  if (!parsed.ok) back('/projects', 'error', parsed.error)
  const { name, description, start_date, deadline, planned_hours, prior_hours } = parsed.value

  // Project managers create and own their own projects (the database enforces pm_id = you).
  const pm_id = profile.id

  const { data, error } = await supabase
    .from('projects')
    .insert({
      code,
      name,
      description,
      pm_id,
      start_date,
      deadline,
      planned_hours,
      prior_hours,
    })
    .select('id')
    .single()
  if (error) {
    // BUG-001 / STLA-098 (update 0012): name the real problem instead of a generic message
    if (error.code === '23505') back('/projects', 'error', `A project with the code ${code} already exists. Choose a different code. Nothing was saved.`)
    if (error.code === '42501' || /row-level security/i.test(error.message)) {
      back('/projects', 'error', 'The project could not be created: the database did not allow it for your account. If you are a Project Manager, ask your System Administrator to apply database update 0012. Nothing was saved.')
    }
    back('/projects', 'error', error.message)
  }
  if (!data) back('/projects', 'error', 'The project could not be confirmed after saving. Refresh the Projects page before trying again.')
  revalidatePath('/', 'layout')
  back(`/projects/${(data as { id: string }).id}`, 'ok', `Project ${code} created. Now assign the team members who will log time on it.`)
}

/**
 * Edit a project's details after creation (name, description, dates, planned and
 * earlier hours). Only the project manager who owns the project can do this:
 * RLS (projects_update) limits updates to the owner, and update 0015 limits which
 * columns can be changed at all. The project code, owner and creation date stay fixed.
 */
export async function updateProject(formData: FormData) {
  const { supabase } = await requireRole('pm')
  const id = text(formData, 'id')
  if (!UUID_RE.test(id)) back('/projects', 'error', 'Invalid project.')
  const ret = `/projects/${id}`
  const parsed = parseProjectDetails(formData)
  if (!parsed.ok) back(`${ret}?edit=1`, 'error', parsed.error)

  const { data, error } = await supabase.from('projects').update(parsed.value).eq('id', id).select('code')
  if (error) {
    if (error.code === '42501' && /permission denied/i.test(error.message)) {
      back(`${ret}?edit=1`, 'error', 'The project could not be changed: the database did not allow it. Ask your System Administrator to apply database update 0015. Nothing was saved.')
    }
    back(`${ret}?edit=1`, 'error', error.message)
  }
  if (!data?.length) back(ret, 'error', 'Only the project manager who owns this project can change it. Nothing was saved.')
  revalidatePath('/', 'layout')
  back(ret, 'ok', `Project ${(data[0] as { code: string }).code} updated.`)
}

export async function setProjectStatus(formData: FormData) {
  const { supabase } = await requireRole('pm')
  const id = text(formData, 'id')
  const ret = text(formData, 'return') === 'detail' ? `/projects/${id}` : '/projects'
  if (!UUID_RE.test(id)) back('/projects', 'error', 'Invalid project.')
  // PRJ-06 / BUG-FM-04: only the two real statuses; anything else is refused, not mapped to "active"
  const status = text(formData, 'status')
  if (status !== 'archived' && status !== 'active') back(ret, 'error', 'Invalid project status. Nothing was changed.')
  const { data, error } = await supabase.from('projects').update({ status }).eq('id', id).select('id')
  if (error) back(ret, 'error', error.message)
  if (!data?.length) back(ret, 'error', 'Only the project manager who owns this project can change it.')
  revalidatePath('/', 'layout')
  back(ret, 'ok', status === 'archived' ? 'Project archived. It no longer appears in timesheets; past hours are kept.' : 'Project reactivated.')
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
  const ret = `/projects/${project}${text(formData, 'qs')}`
  if (!UUID_RE.test(project) || !UUID_RE.test(employee)) back('/projects', 'error', 'Invalid request.')
  const { error } = await supabase.rpc('assign_project_member', { p_project: project, p_employee: employee })
  if (error) back(ret, 'error', error.message)
  revalidatePath('/', 'layout')
  back(ret, 'ok', `${text(formData, 'name') || 'Employee'} was added to the project team and notified.`)
}

export async function unassignMember(formData: FormData) {
  const { supabase } = await requireRole('pm', 'hr', 'chro')
  const project = text(formData, 'project')
  const employee = text(formData, 'employee')
  const ret = `/projects/${project}`
  if (!UUID_RE.test(project) || !UUID_RE.test(employee)) back('/projects', 'error', 'Invalid request.')
  const { error } = await supabase.rpc('unassign_project_member', { p_project: project, p_employee: employee })
  if (error) back(ret, 'error', error.message)
  revalidatePath('/', 'layout')
  back(ret, 'ok', `${text(formData, 'name') || 'Employee'} was removed from the team. Their past time entries are unchanged.`)
}
