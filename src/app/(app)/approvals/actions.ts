'use server'

import { nudgeQueuedPlans } from '@/lib/project-replan-nudge'
import { revalidatePath } from 'next/cache'
import { requireApprover } from '@/lib/auth'
import { UUID_RE } from '@/lib/approval-records'
import { back, friendly } from '@/lib/flash'
import { isIsoDate } from '@/lib/dates'
import { runLeaveCalendarSync } from '@/lib/integrations/google/runtime'

/**
 * After a leave decision is COMMITTED, give the employee's own Google Calendar a nudge (update 0022).
 * It runs outside the approval, never throws, and a Google problem leaves the decision untouched:
 * anything that does not get through here is retried later from the durable queue.
 */
async function nudgeLeaveCalendar(owner: unknown) {
  try {
    if (typeof owner === 'string' && UUID_RE.test(owner)) await runLeaveCalendarSync({ userId: owner })
  } catch { /* the decision stands either way */ }
}

const text = (f: FormData, k: string) => String(f.get(k) ?? '').trim()
const DECISIONS = ['approved', 'rejected', 'changes'] as const
const LABEL: Record<(typeof DECISIONS)[number], string> = { approved: 'approved', rejected: 'rejected', changes: 'sent back for changes' }
const NOTE_MAX = 500

/** A comment is never shortened: too long is an error the approver can fix (update 0011). */
function readNote(f: FormData, path: string) {
  const note = text(f, 'note')
  if (note.length > NOTE_MAX) back(path, 'error', `The comment must be ${NOTE_MAX} characters or fewer (${note.length} entered). Nothing was decided.`)
  return note
}

/**
 * The server-generated version of the request the approver reviewed (update 0011).
 * Required: without it the database refuses the decision, so a missing value is
 * reported here instead of being silently replaced.
 */
function readRevision(f: FormData, path: string) {
  const raw = text(f, 'revision')
  const n = Number(raw)
  if (!/^\d+$/.test(raw) || !Number.isSafeInteger(n) || n < 1) {
    back(path, 'error', 'The reviewed version of this request is missing. Refresh the page, review it again and then decide.')
  }
  return n
}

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
  const note = readNote(formData, path)
  if (decision !== 'approved' && !note) back(path, 'error', 'Please add a comment so the requester knows why.')
  // The version this approver reviewed. If the requester edited the request inside its
  // 30-minute window after the page loaded, the database refuses the decision (update 0011).
  const revision = readRevision(formData, path)
  const { error } = await supabase.rpc('decide_leave', { p_id: id, p_decision: decision, p_note: note, p_revision: revision })
  if (error) back(path, 'error', error.message)
  const { data: owner } = await supabase.from('leave_requests').select('user_id').eq('id', id).maybeSingle()
  await nudgeLeaveCalendar((owner as { user_id?: string } | null)?.user_id)
  if (decision === 'approved') nudgeQueuedPlans()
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
  const note = readNote(formData, path)
  if (decision !== 'approved' && !note) back(path, 'error', 'Please add a comment so the requester knows what to fix.')
  const revision = readRevision(formData, path)
  // Pass the reviewed revision so a decision cannot silently approve a changed timesheet.
  const { error } = await supabase.rpc('decide_timesheet_day', { p_user: user, p_date: date, p_decision: decision, p_note: note, p_revision: revision })
  if (error) back(path, 'error', error.message)
  if (decision === 'approved') nudgeQueuedPlans()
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
  const note = readNote(formData, path)
  if (decision === 'rejected' && !note) back(path, 'error', 'Please add a note so the employee knows why the cancellation was refused.')
  const { error } = await supabase.rpc('decide_leave_cancellation', { p_id: id, p_decision: decision, p_note: note })
  if (error) back(path, 'error', friendly(error.message))
  const { data: cancelled } = await supabase.from('leave_cancellation_requests').select('leave_requests(user_id)').eq('id', id).maybeSingle()
  await nudgeLeaveCalendar((cancelled as { leave_requests?: { user_id?: string } } | null)?.leave_requests?.user_id)
  if (decision === 'approved') nudgeQueuedPlans()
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
  const note = readNote(formData, path)
  if (!note) back(path, 'error', 'Please add a note explaining how the conflict was resolved.')
  const { error } = await supabase.rpc('resolve_time_leave_conflict', { p_id: id, p_action: action, p_note: note })
  if (error) back(path, 'error', friendly(error.message))
  revalidatePath('/', 'layout')
  back(path, 'ok', action === 'accepted' ? 'Exception recorded: the logged work stands alongside the leave. The employee has been notified.' : 'Conflict marked resolved. The employee has been notified.')
}
