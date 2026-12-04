'use server'

import { revalidatePath } from 'next/cache'
import { requireApprover } from '@/lib/auth'
import { UUID_RE } from '@/lib/approval-records'
import { back, friendly } from '@/lib/flash'
import { isIsoDate } from '@/lib/dates'

const text = (f: FormData, k: string) => String(f.get(k) ?? '').trim()
const DECISIONS = ['approved', 'rejected', 'changes'] as const
const LABEL: Record<(typeof DECISIONS)[number], string> = { approved: 'approved', rejected: 'rejected', changes: 'sent back for changes' }

/**
 * Approve / reject / request changes on a leave request.
 * WHO may decide is checked by public.decide_leave() (update 0008): only the
 * requester's assigned approver of the required level — Manager for Employees,
 * Team Leaders and PMs; CHRO for Managers and HR; CEO for the CHRO. Nobody can
 * decide their own request, and HR never decides requests.
 */
export async function decideLeave(formData: FormData) {
  const { supabase } = await requireApprover()
  const path = '/approvals'
  const id = text(formData, 'id')
  const decision = text(formData, 'decision') as (typeof DECISIONS)[number]
  if (!DECISIONS.includes(decision) || !UUID_RE.test(id)) back(path, 'error', 'Invalid request.')
  const note = text(formData, 'note')
  if (note.length > 500) back(path, 'error', 'Keep the decision note to 500 characters or fewer.')
  if (decision !== 'approved' && !note) back(path, 'error', 'Please add a comment so the requester knows why.')
  const p_expected = text(formData, 'revision')
  if (!UUID_RE.test(p_expected)) back(path, 'error', 'Refresh the approval page and review the latest request.')
  const { error } = await supabase.rpc('decide_leave', { p_id: id, p_decision: decision, p_note: note, p_expected })
  if (error) back(path, 'error', error.message)
  revalidatePath('/', 'layout')
  back(path, 'ok', `Leave request ${LABEL[decision]}. The requester has been notified.`)
}

/** Review one daily timesheet. Same routing rules as leave (public.decide_timesheet_day). */
export async function decideTimesheet(formData: FormData) {
  const { supabase } = await requireApprover()
  const path = '/approvals?tab=timesheets'
  const decision = text(formData, 'decision') as (typeof DECISIONS)[number]
  const user = text(formData, 'user')
  const date = text(formData, 'date')
  if (!DECISIONS.includes(decision) || !isIsoDate(date) || !UUID_RE.test(user)) back(path, 'error', 'Invalid request.')
  const note = text(formData, 'note')
  if (note.length > 500) back(path, 'error', 'Keep the decision note to 500 characters or fewer.')
  if (decision !== 'approved' && !note) back(path, 'error', 'Please add a comment so the requester knows what to fix.')
  const p_expected = text(formData, 'revision')
  if (!UUID_RE.test(p_expected)) back(path, 'error', 'Refresh the approval page and review the latest timesheet.')
  const { error } = await supabase.rpc('decide_timesheet_day', { p_user: user, p_date: date, p_decision: decision, p_note: note, p_expected })
  if (error) back(path, 'error', error.message)
  revalidatePath('/', 'layout')
  back(path, 'ok', `Timesheet ${LABEL[decision]}. The requester has been notified.`)
}

/**
 * Approve or reject a request to cancel already-approved leave (migration 0006).
 * public.decide_leave_cancellation() enforces the same routing as the original
 * request and forbids deciding your own. Approving cancels the leave and releases
 * its balance + absence records; rejecting keeps the leave approved.
 */
export async function decideCancellation(formData: FormData) {
  const { supabase } = await requireApprover()
  const path = '/approvals?tab=cancellations'
  const id = text(formData, 'id')
  const decision = text(formData, 'decision')
  if (!UUID_RE.test(id) || (decision !== 'approved' && decision !== 'rejected')) back(path, 'error', 'Invalid request.')
  const note = text(formData, 'note')
  if (note.length > 500) back(path, 'error', 'Keep the decision note to 500 characters or fewer.')
  if (decision === 'rejected' && !note) back(path, 'error', 'Please add a note so the employee knows why the cancellation was refused.')
  const { error } = await supabase.rpc('decide_leave_cancellation', { p_id: id, p_decision: decision, p_note: note })
  if (error) back(path, 'error', friendly(error.message))
  revalidatePath('/', 'layout')
  back(path, 'ok', decision === 'approved' ? 'Leave cancelled. The booking and its balance have been released.' : 'Cancellation refused. The leave stays approved.')
}

/**
 * Resolve a work/leave conflict (migration 0006). Records how it was handled;
 * the existing time entries and leave are never silently changed. Only an
 * authorised approver of the employee may resolve it (checked in the database).
 */
export async function resolveConflict(formData: FormData) {
  const { supabase } = await requireApprover()
  const path = '/approvals?tab=conflicts'
  const id = text(formData, 'id')
  const action = text(formData, 'action')
  if (!UUID_RE.test(id) || !['accepted', 'timesheet_corrected', 'other'].includes(action)) back(path, 'error', 'Invalid request.')
  const note = text(formData, 'note')
  if (note.length > 500) back(path, 'error', 'Keep the decision note to 500 characters or fewer.')
  if (!note) back(path, 'error', 'Please add a note explaining how the conflict was resolved.')
  const { error } = await supabase.rpc('resolve_time_leave_conflict', { p_id: id, p_action: action, p_note: note })
  if (error) back(path, 'error', friendly(error.message))
  revalidatePath('/', 'layout')
  back(path, 'ok', 'Conflict marked resolved. The employee has been notified.')
}
