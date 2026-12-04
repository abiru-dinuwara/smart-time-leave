'use server'

import { revalidatePath } from 'next/cache'
import { requirePersonalWorkflow } from '@/lib/auth'
import { back, friendly } from '@/lib/flash'
import { field, hasErrors, readLeave, validateLeave, type FormState } from '@/lib/validation'

/**
 * Create / edit a leave request, either as a draft or submitted for approval.
 * A request that is already PENDING may be edited only within 30 minutes of its latest
 * submission (update 0010): it stays pending, keeps its id, submission times and deadline,
 * and can never become a draft again. The database is the authority (lr_update RLS +
 * leave_before_write); this action only picks the right path and message.
 * The database decides who approves it (update 0008): the requester's assigned Manager
 * (Employee, Team Leader, PM), CHRO (Manager, HR) or CEO (CHRO) — never from the form.
 * "Today" comes from the company time zone on the server, never from the browser.
 * The database repeats every critical check (migration 0003).
 */
export async function saveLeave(prev: FormState, formData: FormData): Promise<FormState> {
  const { supabase, profile, today } = await requirePersonalWorkflow()
  const id = field(formData, 'id')
  let intent: 'draft' | 'pending' = field(formData, 'intent') === 'draft' ? 'draft' : 'pending'
  let pendingEdit = false
  if (id) {
    const { data: current } = await supabase.from('leave_requests').select('status').eq('id', id).eq('user_id', profile.id).maybeSingle()
    pendingEdit = (current as { status: string } | null)?.status === 'pending'
    if (pendingEdit) intent = 'pending' // a submitted request can never go back to draft
  }
  const input = readLeave(formData)
  const values: Record<string, string> = { ...input }
  const fail = (message: string, errors: FormState['errors'] = {}): FormState => ({ errors, message, values, attempt: prev.attempt + 1 })

  const errors = validateLeave(input, { today, intent })
  if (hasErrors(errors)) return fail('Please fix the highlighted fields.', errors)

  const row = {
    type: input.type,
    start_date: input.start_date,
    end_date: input.end_date,
    half: input.half,
    reason: input.reason,
    status: intent,
  }

  if (id) {
    const { data, error } = await supabase.from('leave_requests').update(row).eq('id', id).eq('user_id', profile.id).select('id')
    if (error) return fail(friendly(error.message))
    if (!data?.length) {
      return fail(pendingEdit
        ? 'The 30-minute editing window has closed, or your approver has already decided this request. Nothing was changed.'
        : 'This request can no longer be edited.')
    }
  } else {
    const { error } = await supabase.from('leave_requests').insert({ ...row, user_id: profile.id })
    if (error) return fail(friendly(error.message))
  }
  revalidatePath('/', 'layout')
  back('/leave', 'ok', pendingEdit
    ? 'Changes saved. Your request is still pending and your approver has been told it was updated.'
    : intent === 'draft' ? 'Draft saved.' : 'Leave request sent for approval. You will be notified of the decision.')
}

/**
 * Cancel a draft, pending or changes-requested request (non-destructive: the record and
 * its history are kept with status "cancelled"). Abandoned drafts are cancelled too —
 * leave requests are never deleted (update 0010). Approved leave cannot be cancelled
 * directly; it needs an approved cancellation request (enforced in the database).
 */
export async function cancelLeave(formData: FormData) {
  const { supabase } = await requirePersonalWorkflow()
  const { error } = await supabase.rpc('cancel_leave', { p_id: field(formData, 'id') })
  if (error) back('/leave', 'error', error.message)
  revalidatePath('/', 'layout')
  back('/leave', 'ok', 'Leave request cancelled.')
}

/**
 * Ask an approver to cancel already-approved, future leave (migration 0006).
 * The requester cannot cancel approved leave directly; the database routes this
 * to the same approver as the original request and keeps the leave approved
 * until they decide.
 */
export async function requestLeaveCancellation(formData: FormData) {
  const { supabase } = await requirePersonalWorkflow()
  const reason = field(formData, 'reason').slice(0, 1000)
  if (!reason) back('/leave', 'error', 'Please give a reason for cancelling this leave.')
  const { error } = await supabase.rpc('request_leave_cancellation', { p_leave: field(formData, 'id'), p_reason: reason })
  if (error) back('/leave', 'error', friendly(error.message))
  revalidatePath('/', 'layout')
  back('/leave', 'ok', 'Cancellation request sent to your approver. The leave stays approved until they decide.')
}
