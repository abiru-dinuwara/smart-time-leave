'use server'

import { revalidatePath } from 'next/cache'
import { requirePersonalWorkflow } from '@/lib/auth'
import { back, friendly } from '@/lib/flash'
import { isIsoDate } from '@/lib/dates'
import type { DailyTimesheet } from '@/lib/types'
import { DESCRIPTION_MAX, TASK_MAX, field, hasErrors, initialFormState, readTimeEntry, validateTimeEntry, type FormState } from '@/lib/validation'
import { cleanCalendarUrl } from '@/lib/calendar/url'

type Db = Awaited<ReturnType<typeof requirePersonalWorkflow>>['supabase']

/**
 * Where to send the employee back to (BUG-TS-07): today's sheet; a day the approver
 * sent back for changes (?correct=); or any other earlier day (?date=, the back-dating
 * view). Decided from the sheet's CURRENT status, never from the browser.
 */
async function pathFor(supabase: Db, user: string, date: string, today: string) {
  if (!date || date === today) return '/timesheet'
  const { data } = await supabase.from('daily_timesheets').select('status').eq('user_id', user).eq('work_date', date).maybeSingle()
  return (data as { status: string } | null)?.status === 'changes' ? `/timesheet?correct=${date}` : `/timesheet?date=${date}`
}

const OUTSIDE_NOTE_MIN = 10
const OUTSIDE_NOTE_MAX = 300

/** The database's own project-date check (0013) may refuse a save the page did not catch. */
function saveFailed(prev: FormState, values: Record<string, string>, message: string): FormState {
  if (message.includes('OUTSIDE_PROJECT_DATES:')) {
    return failed(prev, values, `Warning: ${message.replace(/^.*OUTSIDE_PROJECT_DATES:\s*/, '')}`, {
      outside_dates_note: `Explain why this work is outside the planned project dates (at least ${OUTSIDE_NOTE_MIN} characters).`,
    })
  }
  return failed(prev, values, friendly(message))
}

const failed = (prev: FormState, values: Record<string, string>, message: string, errors: FormState['errors'] = {}): FormState => ({
  errors,
  message,
  values,
  attempt: prev.attempt + 1,
})

/**
 * Add or edit one entry of a daily timesheet.
 * The work date is never taken from the browser: it is today (company time zone)
 * or, for an existing entry, that entry's own date. A different date is only
 * accepted for a timesheet a manager sent back for changes. The database checks
 * all of this again (migration 0003).
 */
export async function saveEntry(prev: FormState, formData: FormData): Promise<FormState> {
  const r = await saveEntryCore(prev, formData)
  if ('path' in r) back(r.path, 'ok', field(formData, 'id') ? 'Entry updated.' : 'Entry added.')
  return r
}

/**
 * The checks and the save behind saveEntry, without the redirect, so several entries can be
 * added in one go (meeting suggestions). Returns {path} when saved, or the form state with the errors.
 */
async function saveEntryCore(prev: FormState, formData: FormData): Promise<FormState | { path: string }> {
  const { supabase, profile, today } = await requirePersonalWorkflow()
  const input = readTimeEntry(formData)
  const values: Record<string, string> = { ...input }
  if (!profile.tracks_time) return failed(prev, values, 'Time tracking is not switched on for your account.')

  const id = field(formData, 'id')
  const sheetDate = field(formData, 'sheet_date')
  let workDate = today

  if (id) {
    const { data: existing } = await supabase.from('time_entries').select('id, work_date').eq('id', id).eq('user_id', profile.id).maybeSingle()
    if (!existing) return failed(prev, values, 'This entry no longer exists.')
    workDate = (existing as { work_date: string }).work_date
  } else if (sheetDate && sheetDate !== today) {
    if (!isIsoDate(sheetDate)) return failed(prev, values, 'Time can only be logged for today.')
    // Allowed when the manager sent this day back for changes, or when it is a recent
    // working day within the organisation's back-dating window. The database re-checks both.
    const [{ data: sheet }, { data: open }] = await Promise.all([
      supabase.from('daily_timesheets').select('status').eq('user_id', profile.id).eq('work_date', sheetDate).maybeSingle(),
      supabase.rpc('timesheet_date_open', { p_user: profile.id, p_date: sheetDate }),
    ])
    const st = (sheet as Pick<DailyTimesheet, 'status'> | null)?.status
    if (st !== 'changes' && !open)
      return failed(prev, values, 'Time can only be logged for today, or a recent working day your organisation allows for back-dating.')
    workDate = sheetDate
  }

  const { data: editable, error: editErr } = await supabase.rpc('timesheet_day_editable', { p_user: profile.id, p_date: workDate })
  if (editErr) return failed(prev, values, friendly(editErr.message))
  if (!editable)
    return failed(prev, values, 'This timesheet can no longer be edited: the 30-minute editing period has ended or it has already been reviewed.')

  // Project access is checked on the server (never trust the project id from the browser).
  // Keeping an entry's existing project is always allowed, so history stays editable after unassignment.
  const [{ data: sameDay }, { data: allowed }, { data: current }] = await Promise.all([
    supabase.from('time_entries').select('id, start_time, end_time').eq('user_id', profile.id).eq('work_date', workDate),
    supabase.rpc('my_loggable_projects'),
    id ? supabase.from('time_entries').select('project_id').eq('id', id).eq('user_id', profile.id).maybeSingle() : Promise.resolve({ data: null }),
  ])
  const keepsProject = (current as { project_id: string } | null)?.project_id === input.project_id
  if (input.project_id && !keepsProject && !((allowed ?? []) as { id: string }[]).some((p) => p.id === input.project_id)) {
    return failed(prev, values, 'Please fix the highlighted fields.', { project_id: 'You are not assigned to this project. Ask the project manager to add you to the team.' })
  }
  const others = ((sameDay ?? []) as { id: string; start_time: string; end_time: string }[]).filter((e) => e.id !== id)
  const { errors, breakMin } = validateTimeEntry(input, others)
  if (hasErrors(errors)) return failed(prev, values, 'Please fix the highlighted fields.', errors)

  // BUG-005 (STLA-097): work outside the project's planned dates is allowed, but needs a short
  // explanation so the project manager can review it. The database enforces the same rule (0013).
  const outsideNote = field(formData, 'outside_dates_note')
  values.outside_dates_note = outsideNote
  const { data: proj } = await supabase.from('projects').select('code, start_date, deadline').eq('id', input.project_id).maybeSingle()
  const p = proj as { code: string; start_date: string | null; deadline: string | null } | null
  const outside = !!p && ((!!p.start_date && workDate < p.start_date) || (!!p.deadline && workDate > p.deadline))
  if (outside) {
    const planned = [p!.start_date && `starts ${p!.start_date}`, p!.deadline && `deadline ${p!.deadline}`].filter(Boolean).join(', ')
    if (outsideNote.length < OUTSIDE_NOTE_MIN || outsideNote.length > OUTSIDE_NOTE_MAX) {
      return failed(
        prev,
        values,
        `Warning: ${workDate} is outside the planned dates of project ${p!.code} (${planned}). You can still log this work — add a short explanation and save again. Your project manager will be notified to review it.`,
        { outside_dates_note: outsideNote.length > OUTSIDE_NOTE_MAX
          ? `The explanation must be ${OUTSIDE_NOTE_MAX} characters or fewer (${outsideNote.length} entered).`
          : `Explain why this work is outside the planned project dates (at least ${OUTSIDE_NOTE_MIN} characters).` },
      )
    }
  }

  const row = {
    project_id: input.project_id,
    task: input.task,
    description: input.description,
    start_time: input.start_time,
    end_time: input.end_time,
    break_min: breakMin,
    // only sent when needed, so this build still saves ordinary entries before migration 0013 is applied
    ...(outside ? { outside_dates_note: outsideNote } : {}),
  }

  if (id) {
    const { data, error } = await supabase.from('time_entries').update(row).eq('id', id).eq('user_id', profile.id).select('id')
    if (error) return saveFailed(prev, values, error.message)
    if (!data?.length) return failed(prev, values, 'This entry can no longer be edited.')
  } else {
    const { error } = await supabase.from('time_entries').insert({ ...row, user_id: profile.id, work_date: workDate })
    if (error) return saveFailed(prev, values, error.message)
  }
  revalidatePath('/', 'layout')
  return { path: await pathFor(supabase, profile.id, workDate, today) }
}

export async function deleteEntry(formData: FormData) {
  const { supabase, profile, today } = await requirePersonalWorkflow()
  const id = field(formData, 'id')
  const { data: existing } = await supabase.from('time_entries').select('work_date').eq('id', id).eq('user_id', profile.id).maybeSingle()
  const date = (existing as { work_date: string } | null)?.work_date ?? today
  const path = await pathFor(supabase, profile.id, date, today)
  const { data, error } = await supabase.from('time_entries').delete().eq('id', id).eq('user_id', profile.id).select('id')
  if (error) back(path, 'error', error.message)
  if (!data?.length) back(path, 'error', 'This entry can no longer be deleted.')
  revalidatePath('/', 'layout')
  back(path, 'ok', 'Entry deleted.')
}

/**
 * Submit today's timesheet (or resubmit a day the manager sent back).
 * The submission time is set by the database, never by the browser.
 */
export async function submitDay(formData: FormData) {
  const { supabase, profile, today } = await requirePersonalWorkflow()
  const date = field(formData, 'date')
  if (date && !isIsoDate(date)) back('/timesheet', 'error', 'Invalid date.')
  const path = await pathFor(supabase, profile.id, date, today)
  const { data, error } = await supabase.rpc('submit_timesheet_day', { p_date: date && date !== today ? date : null })
  if (error) back(path, 'error', error.message)
  revalidatePath('/', 'layout')
  // after submitting, a corrected day is no longer "changes": show it in the date view
  back(await pathFor(supabase, profile.id, date, today), 'ok', `Timesheet submitted (${data} entr${data === 1 ? 'y' : 'ies'}). Your approver has been notified. You can still edit it for 30 minutes.`)
}

// ---------------------------------------------------------------------------
// Meeting suggestions (update 0016)
// ---------------------------------------------------------------------------

/** Only these return paths are accepted from the browser. */
const RETURN_RE = /^\/timesheet(\?(date|correct)=\d{4}-\d{2}-\d{2})?$/
const returnPath = (f: FormData) => {
  const p = field(f, 'return_path')
  return RETURN_RE.test(p) ? p : '/timesheet'
}

/** Save the private calendar address of the signed-in person (one per person). */
export async function saveCalendarLink(formData: FormData) {
  const { supabase, profile } = await requirePersonalWorkflow()
  const path = returnPath(formData)
  const checked = cleanCalendarUrl(field(formData, 'ics_url'))
  if (!checked.ok) back(path, 'error', checked.error)
  const { error } = await supabase.from('calendar_links').upsert({ user_id: profile.id, ics_url: (checked as { url: string }).url, updated_at: new Date().toISOString() })
  if (error) back(path, 'error', error.message)
  back(path, 'ok', 'Calendar connected. Click "Load my meetings" to see today\'s meetings.')
}

export async function removeCalendarLink(formData: FormData) {
  const { supabase, profile } = await requirePersonalWorkflow()
  const path = returnPath(formData)
  const { error } = await supabase.from('calendar_links').delete().eq('user_id', profile.id)
  if (error) back(path, 'error', error.message)
  back(path, 'ok', 'Your calendar address was removed.')
}

/**
 * Add the ticked meetings as ordinary time entries. Every entry goes through exactly the same
 * checks as an entry typed by hand (project access, overlaps, editing window, project dates).
 * Nothing is submitted: the person still reviews the day and submits it as usual.
 */
export async function addMeetings(formData: FormData) {
  const { today } = await requirePersonalWorkflow()
  const path = returnPath(formData)
  const date = field(formData, 'date')
  if (!isIsoDate(date)) back(path, 'error', 'Invalid date.')
  const count = Math.min(Number(field(formData, 'count')) || 0, 60)
  let added = 0
  const skipped: string[] = []
  for (let i = 0; i < count; i++) {
    if (field(formData, `m${i}_on`) !== 'on') continue
    const title = field(formData, `m${i}_title`) || 'Meeting'
    const fd = new FormData()
    fd.set('project_id', field(formData, `m${i}_project`))
    fd.set('task', title.slice(0, TASK_MAX))
    fd.set('description', `Meeting: ${title}`.slice(0, DESCRIPTION_MAX))
    fd.set('start_time', field(formData, `m${i}_start`))
    fd.set('end_time', field(formData, `m${i}_end`))
    fd.set('break_min', '0')
    if (date !== today) fd.set('sheet_date', date)
    const r = await saveEntryCore(initialFormState, fd)
    if ('path' in r) added++
    else skipped.push(`${title} (${r.errors.project_id ?? r.errors.start_time ?? r.errors.end_time ?? r.errors.task ?? r.message ?? 'not saved'})`)
  }
  if (added === 0 && skipped.length === 0) back(path, 'error', 'Tick at least one meeting to add.')
  revalidatePath('/', 'layout')
  const msg = `${added} meeting${added === 1 ? '' : 's'} added to your timesheet.${skipped.length ? ` Not added: ${skipped.join('; ')}` : ''}`
  back(path, skipped.length && !added ? 'error' : 'ok', msg)
}
