import { isIsoDate } from './dates'

/** The project fields a project manager can set when creating a project and change later. */
export type ProjectDetails = {
  name: string
  description: string
  start_date: string | null
  deadline: string | null
  planned_hours: number
  prior_hours: number
}

/** Hours: a blank box is an error, never a silent 0 (PRJ-05, update 0011). "0" is a real value. */
const hours = (v: string) => (v === '' ? NaN : Number(v))

/**
 * Reads and checks the editable project details from a submitted form.
 * Shared by "New project" and "Edit details" so both apply exactly the same rules.
 * The database checks the same rules again (projects_validate trigger, column checks).
 */
export function parseProjectDetails(form: { get(name: string): unknown }): { ok: true; value: ProjectDetails } | { ok: false; error: string } {
  const text = (k: string) => String(form.get(k) ?? '').trim()
  const name = text('name')
  const description = text('description')
  const start = text('start_date')
  const deadline = text('deadline')
  const planned = hours(text('planned_hours'))
  const prior = hours(text('prior_hours'))

  if (!name) return { ok: false, error: 'Enter a project name.' }
  if (name.length > 120) return { ok: false, error: `The project name must be 120 characters or fewer (${name.length} entered). Nothing was saved.` }
  if (description.length > 1000) return { ok: false, error: `The description must be 1,000 characters or fewer (${description.length} entered). Nothing was saved.` }
  if ((start && !isIsoDate(start)) || (deadline && !isIsoDate(deadline))) return { ok: false, error: 'Check the dates.' }
  if (start && deadline && deadline < start) return { ok: false, error: 'The deadline cannot be before the start date.' }
  if (!Number.isFinite(planned) || planned < 0 || !Number.isFinite(prior) || prior < 0)
    return { ok: false, error: 'Enter planned hours and earlier hours as numbers (0 or more). Nothing was saved.' }

  return {
    ok: true,
    value: { name, description, start_date: start || null, deadline: deadline || null, planned_hours: planned, prior_hours: prior },
  }
}
