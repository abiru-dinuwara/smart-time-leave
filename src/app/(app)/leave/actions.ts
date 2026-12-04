'use server'

import { revalidatePath } from 'next/cache'
import { UUID_RE } from '@/lib/approval-records'
import { requirePersonalWorkflow } from '@/lib/auth'
import type { TeamClash } from '@/lib/types'
import { isIsoDate } from '@/lib/dates'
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
  const intent = field(formData, 'intent')
  const input = readLeave(formData)
  const values: Record<string, string> = { ...input }
  const fail = (message: string, errors: FormState['errors'] = {}): FormState => ({ errors, message, values, attempt: prev.attempt + 1 })

  if (!['draft', 'submit', 'edit_pending', 'resubmit'].includes(intent) || (id && !UUID_RE.test(id))) {
    return fail('Choose a valid leave action.')
  }
  let current: { status: string; start_date: string; end_date: string } | null = null
  if (id) {
    const result = await supabase.from('leave_requests').select('status, start_date, end_date').eq('id', id).eq('user_id', profile.id).maybeSingle()
    if (result.error) return fail('The leave request could not be loaded. Try again.')
    if (!result.data) return fail('This leave request is no longer available.')
    current = result.data
  }
  const pendingEdit = intent === 'edit_pending'
  const allowed = current
    ? current.status === 'pending' ? pendingEdit
      : current.status === 'changes' ? ['draft', 'resubmit'].includes(intent)
      : current.status === 'draft' && ['draft', 'submit'].includes(intent)
    : ['draft', 'submit'].includes(intent)
  if (!allowed) return fail('This leave request changed. Reopen it to see the actions available.')
  const status = intent === 'draft' ? 'draft' : 'pending'
  const keepPastDates = Boolean(current && ['pending', 'changes'].includes(current.status)
    && current.start_date === input.start_date && current.end_date === input.end_date)
  const errors = validateLeave(input, { today, intent: status, keepPastDates })
  if (hasErrors(errors)) return fail('Please fix the highlighted fields.', errors)

  const row = {
    type: input.type,
    start_date: input.start_date,
    end_date: input.end_date,
    half: input.half,
    reason: input.reason,
    status,
  }

  if (id && current) {
    const { data, error } = await supabase.from('leave_requests').update(row).eq('id', id).eq('user_id', profile.id).eq('status', current.status).select('id')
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
  const reason = field(formData, 'reason')
  if (reason.length > 1000) back('/leave', 'error', 'Keep the cancellation reason to 1000 characters or fewer.')
  if (!reason) back('/leave', 'error', 'Please give a reason for cancelling this leave.')
  const { error } = await supabase.rpc('request_leave_cancellation', { p_leave: field(formData, 'id'), p_reason: reason })
  if (error) back('/leave', 'error', friendly(error.message))
  revalidatePath('/', 'layout')
  back('/leave', 'ok', 'Cancellation request sent to your approver. The leave stays approved until they decide.')
}

type LeavePreviewYear = {
  leave_year: number
  allocated: number | null
  used: number | null
  pending: number
  requested: number
  remaining: number | null
}

export async function leavePreview(type: string, start: string, end: string, half: string, id?: string) {
  const { supabase } = await requirePersonalWorkflow()
  if (!isIsoDate(start) || !isIsoDate(end) || end < start || (id && !UUID_RE.test(id))) return null
  const [balance, clash] = await Promise.all([
    supabase.rpc('preview_leave', { p_type: type, p_start: start, p_end: end, p_half: half, p_edit: id || null }),
    supabase.rpc('team_leave_clash', { p_start: start, p_end: end, p_half: half }),
  ])
  if (balance.error || clash.error) return null
  return { years: (balance.data ?? []) as LeavePreviewYear[], clash: clash.data as TeamClash }
}
