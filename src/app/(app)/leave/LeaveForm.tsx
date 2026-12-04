'use client'

import Link from 'next/link'
import { useActionState, useEffect, useState, type ChangeEvent, type FormEvent } from 'react'
import { Field, Notice } from '@/components/ui'
import type { ApproverInfo } from '@/lib/routing'
import { LEAVE_LABEL, type LeaveType } from '@/lib/types'
import { REASON_MAX, hasErrors, initialFormState, readLeave, validateLeave, type FieldErrors } from '@/lib/validation'
import { isIsoDate } from '@/lib/dates'
import { leavePreview, saveLeave } from './actions'
import Countdown from '../timesheet/Countdown'

/**
 * new      — a new request (Submit / Save as draft)
 * draft    — editing an unsubmitted draft (Submit / Save as draft)
 * changes  — the approver asked for changes (Resubmit / Save as draft)
 * pending  — a submitted request inside its 30-minute editing window (Save changes only;
 *            it stays pending and the deadline does not move)
 */
export type LeaveFormMode = 'new' | 'draft' | 'changes' | 'pending'

export interface LeaveFormValues {
  id?: string
  type: string
  start_date: string
  end_date: string
  half: string
  reason: string
}

/**
 * New / edit leave request. `today` is the company's date, supplied by the server.
 * The Last Day picker's minimum follows the First Day, and both refuse past dates.
 */
export default function LeaveForm({
  today,
  req,
  approver,
  mode = req?.id ? 'draft' : 'new',
  editUntil,
}: {
  today: string
  req?: LeaveFormValues
  mode?: LeaveFormMode
  /** Pending edits: the database deadline (last submission + 30 minutes). */
  editUntil?: string | null
  /** Where the request goes (the assigned Manager, CHRO or CEO), and whether submitting is possible. */
  approver: Pick<ApproverInfo, 'sentence' | 'blocked'>
}) {
  const [state, action, pending] = useActionState(saveLeave, initialFormState)
  const v = state.values ?? req ?? { type: '', start_date: '', end_date: '', half: 'none', reason: '' }
  return (
    // remount with the submitted values after a server-side error
    <Inner key={state.attempt} today={today} id={req?.id} v={v} originalDates={req} serverErrors={state.errors} message={state.message} action={action} pending={pending} approver={approver} mode={mode} editUntil={editUntil ?? null} />
  )
}

function Inner({
  today,
  id,
  v,
  originalDates,
  serverErrors,
  message,
  action,
  pending,
  approver,
  mode,
  editUntil,
}: {
  today: string
  id?: string
  originalDates?: Pick<LeaveFormValues, 'start_date' | 'end_date'>
  v: Record<string, string> | LeaveFormValues
  serverErrors: FieldErrors
  message?: string
  action: (fd: FormData) => void
  pending: boolean
  approver: Pick<ApproverInfo, 'sentence' | 'blocked'>
  mode: LeaveFormMode
  editUntil: string | null
}) {
  const isPendingEdit = mode === 'pending'
  const allowsOriginalDates = isPendingEdit || mode === 'changes'
  // The countdown reaching zero disables saving here; the database refuses late edits regardless.
  const [expired, setExpired] = useState(() => isPendingEdit && (!editUntil || new Date(editUntil).getTime() <= Date.now()))
  useEffect(() => {
    if (!isPendingEdit || !editUntil) return
    const ms = new Date(editUntil).getTime() - Date.now()
    if (ms <= 0) {
      setExpired(true)
      return
    }
    const t = setTimeout(() => setExpired(true), ms)
    return () => clearTimeout(t)
  }, [isPendingEdit, editUntil])
  const [type, setType] = useState(v.type ?? '')
  const [start, setStart] = useState(v.start_date ?? '')
  const [end, setEnd] = useState(v.end_date ?? '')
  const [half, setHalf] = useState(v.half || 'none')
  const [clientErrors, setClientErrors] = useState<FieldErrors>({})
  const [checked, setChecked] = useState(false)
  const [lastIntent, setLastIntent] = useState<'draft' | 'pending'>('pending')
  const errors: FieldErrors = checked ? clientErrors : serverErrors
  const uid = id ?? 'new'
  const keepPastDates = allowsOriginalDates && start === originalDates?.start_date && end === originalDates?.end_date

  const canPreview = Object.hasOwn(LEAVE_LABEL, type) && isIsoDate(start) && isIsoDate(end) && end >= start
    && (half === 'none' || end === start)
  const selection = JSON.stringify([type, start, end, half, id])
  const [quote, setQuote] = useState<{ selection: string; result: Awaited<ReturnType<typeof leavePreview>> }>()
  useEffect(() => {
    if (!canPreview) return
    let cancelled = false
    const timer = setTimeout(() => {
      void leavePreview(type, start, end, half, id)
        .then((result) => { if (!cancelled) setQuote({ selection, result }) })
        .catch(() => { if (!cancelled) setQuote({ selection, result: null }) })
    }, 250)
    return () => { cancelled = true; clearTimeout(timer) }
  }, [canPreview, selection, type, start, end, half, id])
  const result = quote?.selection === selection ? quote.result : undefined

  function changeStart(value: string) {
    setStart(value)
    // keep the range valid: Last Day can never be before First Day
    if (value && (!end || end < value || half !== 'none')) setEnd(value)
  }
  function changeHalf(value: string) {
    setHalf(value)
    if (value !== 'none' && start) setEnd(start)
  }

  function onSubmit(e: FormEvent<HTMLFormElement>) {
    const submitter = (e.nativeEvent as SubmitEvent).submitter as HTMLButtonElement | null
    const intent = submitter?.value === 'draft' && !isPendingEdit ? 'draft' : 'pending'
    const found = validateLeave(readLeave(new FormData(e.currentTarget)), { today, intent, keepPastDates })
    setLastIntent(intent)
    setClientErrors(found)
    setChecked(true)
    if (hasErrors(found)) {
      e.preventDefault()
      const first = Object.keys(found)[0]
      const control = e.currentTarget.elements.namedItem(first)
      if (control instanceof HTMLElement) control.focus()
    }
  }

  function onChange(e: FormEvent<HTMLFormElement>) {
    if (checked || hasErrors(serverErrors)) {
      setClientErrors(validateLeave(readLeave(new FormData(e.currentTarget)), { today, intent: lastIntent, keepPastDates }))
      setChecked(true)
    }
  }

  return (
    <form action={action} onSubmit={onSubmit} onChange={onChange} noValidate>
      {id && <input type="hidden" name="id" value={id} />}
      {message && !checked && <Notice kind="bad">{message}</Notice>}
      <div className="frow">
        <Field label="Leave type" required error={errors.type} htmlFor={`lt-${uid}`}>
          <select id={`lt-${uid}`} name="type" value={type} onChange={(e) => setType(e.target.value)} required aria-invalid={Boolean(errors.type)}>
            <option value="" disabled>Choose…</option>
            {(Object.keys(LEAVE_LABEL) as LeaveType[]).map((t) => <option key={t} value={t}>{LEAVE_LABEL[t]}</option>)}
          </select>
        </Field>
        <Field label="First day" required error={errors.start_date} hint="Today or later" htmlFor={`ls-${uid}`}>
          <input
            id={`ls-${uid}`}
            type="date"
            name="start_date"
            min={keepPastDates ? start : today}
            value={start}
            onChange={(e: ChangeEvent<HTMLInputElement>) => changeStart(e.target.value)}
            required
            aria-invalid={Boolean(errors.start_date)}
          />
        </Field>
        <Field label="Last day" required error={errors.end_date} hint={half !== 'none' ? 'Same as first day for half-day leave' : 'Same day for single-day leave'} htmlFor={`le-${uid}`}>
          <input
            id={`le-${uid}`}
            type="date"
            name="end_date"
            min={start || today}
            value={end}
            onChange={(e: ChangeEvent<HTMLInputElement>) => setEnd(e.target.value)}
            readOnly={half !== 'none'}
            required
            aria-invalid={Boolean(errors.end_date)}
          />
        </Field>
        <Field label="Half day?" required error={errors.half} htmlFor={`lh-${uid}`}>
          <select id={`lh-${uid}`} name="half" value={half} onChange={(e: ChangeEvent<HTMLSelectElement>) => changeHalf(e.target.value)} required aria-invalid={Boolean(errors.half)}>
            <option value="none">Full day(s)</option>
            <option value="AM">Morning only</option>
            <option value="PM">Afternoon only</option>
          </select>
        </Field>
      </div>
      <Field label="Reason for leave" required error={errors.reason} htmlFor={`lr-${uid}`}>
        <textarea id={`lr-${uid}`} name="reason" defaultValue={v.reason} maxLength={REASON_MAX} required aria-invalid={Boolean(errors.reason)} />
      </Field>
      <p className="hint-line" style={{ marginBottom: 10 }}>
        Leave uses your working schedule and company holidays. Your balance and overlapping requests are checked when you submit. {approver.blocked ? null : approver.sentence}
      </p>
      {canPreview && <div className="hint-line" aria-live="polite" style={{ marginBottom: 10 }}>
        {result === undefined ? 'Checking your dates…' : result === null ? 'Leave preview is unavailable. Verify your dates and try again.' : (
          <>
            {result.years.every((y) => y.requested === 0) && <p>The selected dates or session have no scheduled working time.</p>}
            <ul>
              {result.years.map((y) => (
                <li key={y.leave_year}>
                  <b>{y.leave_year}</b> · {y.requested} days requested · {y.allocated ?? 'Unlimited'} entitlement ·
                  {' '}{y.used ?? 'Unavailable'} used · {y.pending} pending · {y.allocated === null ? 'Unlimited' : y.remaining ?? 'Unavailable'} projected remaining
                </li>
              ))}
            </ul>
            {result.clash.affected > 0 && (
              <p>{result.clash.affected} colleagues overlap these dates. {result.clash.approved} approved · {result.clash.pending} pending.</p>
            )}
          </>
        )}
      </div>}
      {approver.blocked && (
        <Notice kind="warn" title={isPendingEdit ? 'You cannot change this request' : 'You cannot submit leave yet'}>
          {approver.sentence}{isPendingEdit ? '' : ' You can save a draft meanwhile.'}
        </Notice>
      )}
      {isPendingEdit && (
        expired ? (
          <Notice kind="warn" title="Editing window closed">The 30-minute editing window has ended. Your request stays pending as it is; you can still cancel it.</Notice>
        ) : (
          <p className="hint-line" style={{ marginBottom: 10 }}>
            Editing time remaining: {editUntil ? <Countdown until={editUntil} /> : null}. Saving keeps the request pending with your approver and does not restart this time.
          </p>
        )
      )}
      <div className="row">
        {isPendingEdit ? (
          <button className="btn primary" type="submit" name="intent" value="edit_pending" disabled={pending || approver.blocked || expired}>
            {pending ? 'Saving…' : 'Save changes'}
          </button>
        ) : (
          <>
            <button className="btn primary" type="submit" name="intent" value={mode === 'changes' ? 'resubmit' : 'submit'} disabled={pending || approver.blocked}>
              {pending ? 'Sending…' : mode === 'changes' ? 'Resubmit for approval' : 'Submit request'}
            </button>
            <button className="btn" type="submit" name="intent" value="draft" disabled={pending}>Save as draft</button>
          </>
        )}
        {id && <Link className="btn" href="/leave">{isPendingEdit ? 'Close' : 'Cancel'}</Link>}
      </div>
    </form>
  )
}
