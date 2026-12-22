'use server'

import { revalidatePath } from 'next/cache'
import { requireContext, requirePersonalWorkflow } from '@/lib/access/auth'
import { back, friendly } from '@/lib/shared/flash'
import { HALF_VALUES, REASON_MAX, field, hasErrors, isLeaveIntent, readLeave, tooLong, validateLeave, type FormState, type LeaveIntent } from '@/lib/shared/validation'
import { isIsoDate } from '@/lib/shared/dates'
import { UUID_RE } from '@/lib/reports/approval-records'
import { LEAVE_LABEL, type TeamClash } from '@/lib/shared/types'
import { runLeaveCalendarSync } from '@/lib/integrations/google/runtime'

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
  const rawIntent = field(formData, 'intent')
  const input = readLeave(formData)
  const values: Record<string, string> = { ...input }
  const fail = (message: string, errors: FormState['errors'] = {}): FormState => ({ errors, message, values, attempt: prev.attempt + 1 })

  // The action is never guessed (BUG-FM-05): every button sends an explicit intent.
  if (!isLeaveIntent(rawIntent)) return fail('Choose Save as draft or Submit. Nothing was saved.')
  const intent: LeaveIntent = rawIntent

  // The intent must match the request as it is NOW in the database.
  let current: { status: string } | null = null
  if (id) {
    const { data, error } = await supabase.from('leave_requests').select('status').eq('id', id).eq('user_id', profile.id).maybeSingle()
    if (error) return fail(`Your request could not be loaded (${error.message}). Nothing was saved.`)
    current = data as { status: string } | null
    if (!current) return fail('That leave request was not found. Nothing was saved.')
  }
  const status = current?.status ?? 'new'
  const allowed: Record<LeaveIntent, string[]> = {
    draft: ['new', 'draft', 'changes'],
    submit: ['new', 'draft'],
    resubmit: ['changes'],
    edit_pending: ['pending'],
  }
  if (!allowed[intent].includes(status)) {
    return fail(status === 'pending'
      ? 'This request has already been submitted. Reload the page to edit it within its 30-minute window. Nothing was saved.'
      : status === 'new'
        ? 'Choose Save as draft or Submit. Nothing was saved.'
        : `This request is ${status} and cannot be changed this way. Reload the page. Nothing was saved.`)
  }

  const dbStatus = intent === 'draft' ? 'draft' : 'pending'
  const errors = validateLeave(input, { today, intent: dbStatus })
  if (hasErrors(errors)) return fail('Please fix the highlighted fields. Nothing was saved.', errors)

  const row = {
    type: input.type,
    start_date: input.start_date,
    end_date: input.end_date,
    half: input.half,
    reason: input.reason,
    status: dbStatus,
  }

  if (id) {
    const { data, error } = await supabase.from('leave_requests').update(row).eq('id', id).eq('user_id', profile.id).select('id')
    if (error) return fail(friendly(error.message))
    if (!data?.length) {
      return fail(intent === 'edit_pending'
        ? 'The 30-minute editing window has closed, or your approver has already decided this request. Nothing was changed.'
        : 'This request can no longer be edited. Nothing was changed.')
    }
  } else {
    const { error } = await supabase.from('leave_requests').insert({ ...row, user_id: profile.id })
    if (error) return fail(friendly(error.message))
  }
  revalidatePath('/', 'layout')
  back('/leave', 'ok', {
    edit_pending: 'Changes saved. Your request is still pending and your approver has been told it was updated.',
    draft: 'Draft saved. It has not been sent for approval.',
    submit: 'Leave request sent for approval. You will be notified of the decision.',
    resubmit: 'Leave request resubmitted for approval.',
  }[intent])
}

export interface LeavePreview {
  ok: boolean
  error?: string
  days?: number
  zeroSession?: boolean
  nonWorking?: string[]
  holidays?: { date: string; name: string }[]
  years?: { year: number; unlimited: boolean; allocated: number | null; approved: number; pending: number; requested: number; remaining_after: number | null }[]
  clash?: TeamClash | null
  clashError?: string
}

/**
 * Live, read-only preview while the form is filled in (BUG-LV-04/05, UX-05/06/07):
 * the working days in the requester's OWN schedule, the balance of every calendar
 * year touched, and colleagues off on exactly these dates. Nothing is saved; the
 * database repeats every check on submit.
 */
export async function previewLeave(input: { type: string; start_date: string; end_date: string; half: string; exclude?: string }): Promise<LeavePreview> {
  const { supabase } = await requirePersonalWorkflow()
  const half = (HALF_VALUES as readonly string[]).includes(input.half) ? input.half : null
  if (!Object.hasOwn(LEAVE_LABEL, input.type) || !isIsoDate(input.start_date) || !isIsoDate(input.end_date) || !half) {
    return { ok: false }
  }
  const exclude = input.exclude && UUID_RE.test(input.exclude) ? input.exclude : null
  const [pv, cl] = await Promise.all([
    supabase.rpc('leave_request_preview', { p_type: input.type, p_start: input.start_date, p_end: input.end_date, p_half: half, p_exclude: exclude }),
    supabase.rpc('team_leave_clash', { p_start: input.start_date, p_end: input.end_date, p_half: half }),
  ])
  if (pv.error) return { ok: false, error: `The working days could not be calculated: ${friendly(pv.error.message)}` }
  const d = pv.data as { error: string | null; days: number; zero_session: boolean; non_working: string[]; holidays: { date: string; name: string }[]; years: LeavePreview['years'] }
  if (d.error) return { ok: false, error: d.error }
  return {
    ok: true,
    days: Number(d.days),
    zeroSession: d.zero_session,
    nonWorking: d.non_working,
    holidays: d.holidays,
    years: d.years,
    clash: cl.error ? null : (cl.data as TeamClash),
    clashError: cl.error ? 'Team availability could not be loaded.' : undefined,
  }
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
  if (!reason) back('/leave', 'error', 'Please give a reason for cancelling this leave.')
  if (reason.length > REASON_MAX) back('/leave', 'error', `${tooLong('The reason', REASON_MAX, reason.length)} Nothing was sent.`)
  const { error } = await supabase.rpc('request_leave_cancellation', { p_leave: field(formData, 'id'), p_reason: reason })
  if (error) back('/leave', 'error', friendly(error.message))
  revalidatePath('/', 'layout')
  back('/leave', 'ok', 'Cancellation request sent to your approver. The leave stays approved until they decide.')
}

// ---------------------------------------------------------------------------
// Leave in my calendar (update 0017)
// ---------------------------------------------------------------------------
export async function rotateCalendarFeed() {
  const { supabase } = await requirePersonalWorkflow()
  const { error } = await supabase.rpc('rotate_calendar_feed')
  if (error) back('/leave', 'error', error.message)
  revalidatePath('/leave')
  back('/leave', 'ok', 'Your calendar link is ready. Copy it into your calendar app.')
}

export async function revokeCalendarFeed() {
  const { supabase } = await requirePersonalWorkflow()
  const { error } = await supabase.rpc('revoke_calendar_feed')
  if (error) back('/leave', 'error', error.message)
  revalidatePath('/leave')
  back('/leave', 'ok', 'Your calendar link was turned off. Calendar apps that used it will stop showing your leave.')
}

/**
 * "Retry calendar sync" for the signed-in employee's own leave (update 0022). It only resets the failed
 * days and runs them again; the leave itself, its balance and its history are never touched.
 */
export async function retryLeaveCalendarSync(formData: FormData) {
  const { supabase, user } = await requireContext()
  const id = String(formData.get('id') ?? '').trim()
  const path = '/leave?tab=history'
  const { data, error } = await supabase.rpc('leave_calendar_retry', { p_leave: id || null })
  if (error) back(path, 'error', 'Those days could not be queued again just now. Please try again.')
  const n = Number(data ?? 0)
  const sync = await runLeaveCalendarSync({ userId: user.id })
  revalidatePath('/', 'layout')
  if (!sync) back(path, 'error', 'Calendar sync could not run. Check the Google Calendar connection or ask your administrator to check the server logs.')
  if (sync.failed || sync.retrying) back(path, 'error', 'Some calendar events could not be synced. Check the status below and reconnect if needed.')
  if (!sync.claimed) back(path, 'ok', n > 0 ? 'The failed days were queued. Check your connection and try again shortly.' : 'No calendar events are due for retry yet. Check your connection and try again shortly.')
  back(path, 'ok', 'Calendar sync completed for the available days. Check the status below.')
}
