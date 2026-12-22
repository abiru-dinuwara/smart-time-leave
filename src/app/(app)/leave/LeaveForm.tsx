'use client'

import Link from 'next/link'
import { useActionState, useEffect, useRef, useState, type ChangeEvent, type FormEvent } from 'react'
import { Field, Notice } from '@/components/ui'
import type { ApproverInfo } from '@/lib/access/routing'
import { LEAVE_LABEL, type LeaveType } from '@/lib/shared/types'
import { fmtRange, n1 } from '@/lib/shared/dates'
import { REASON_MAX, focusFirstInvalid, hasErrors, initialFormState, readLeave, validateLeave, type FieldErrors, type LeaveIntent } from '@/lib/shared/validation'
import { previewLeave, saveLeave, type LeavePreview } from './actions'
import Countdown from '../timesheet/Countdown'
import LimitedText from '@/components/LimitedText'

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
    <Inner key={state.attempt} today={today} id={req?.id} v={v} serverErrors={state.errors} message={state.message} action={action} pending={pending} approver={approver} mode={mode} editUntil={editUntil ?? null} />
  )
}

function Inner({
  today,
  id,
  v,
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
  const formRef = useRef<HTMLFormElement>(null)

  // Live preview: working days in MY schedule, balance per year, who else is off (read-only).
  const [preview, setPreview] = useState<LeavePreview | null>(null)
  const [previewing, setPreviewing] = useState(false)
  const seq = useRef(0)
  useEffect(() => {
    if (!type || !start || !end || end < start) {
      setPreview(null)
      return
    }
    const n = ++seq.current
    setPreviewing(true)
    const t = setTimeout(() => {
      previewLeave({ type, start_date: start, end_date: end, half, exclude: id })
        .then((p) => { if (n === seq.current) setPreview(p) })
        .catch(() => { if (n === seq.current) setPreview({ ok: false, error: 'The preview could not be loaded. Your request will still be checked when you submit.' }) })
        .finally(() => { if (n === seq.current) setPreviewing(false) })
    }, 350)
    return () => clearTimeout(t)
  }, [type, start, end, half, id])

  // after a refused submission, put the cursor on the first field to fix
  useEffect(() => {
    if (hasErrors(serverErrors)) focusFirstInvalid(formRef.current, serverErrors)
  }, [serverErrors])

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
    const intent = submitter?.value === 'draft' ? 'draft' : 'pending'
    const found = validateLeave(readLeave(new FormData(e.currentTarget)), { today, intent })
    setLastIntent(intent)
    setClientErrors(found)
    setChecked(true)
    if (hasErrors(found)) {
      e.preventDefault()
      focusFirstInvalid(e.currentTarget, found)
    }
  }

  function onChange(e: FormEvent<HTMLFormElement>) {
    if (checked || hasErrors(serverErrors)) {
      setClientErrors(validateLeave(readLeave(new FormData(e.currentTarget)), { today, intent: lastIntent }))
      setChecked(true)
    }
  }

  return (
    <form ref={formRef} action={action} onSubmit={onSubmit} onChange={onChange} noValidate aria-busy={pending}>
      {id && <input type="hidden" name="id" value={id} />}
      {message && !checked && <Notice kind="bad">{message}</Notice>}
      <div className="frow">
        <Field label="Leave type" required error={errors.type} htmlFor={`lt-${uid}`}>
          <select id={`lt-${uid}`} name="type" value={type} onChange={(e: ChangeEvent<HTMLSelectElement>) => setType(e.target.value)} required aria-invalid={Boolean(errors.type)}>
            <option value="" disabled>Choose…</option>
            {(Object.keys(LEAVE_LABEL) as LeaveType[]).map((t) => <option key={t} value={t}>{LEAVE_LABEL[t]}</option>)}
          </select>
        </Field>
        <Field label="First day" required error={errors.start_date} hint="Today or later" htmlFor={`ls-${uid}`}>
          <input
            id={`ls-${uid}`}
            type="date"
            name="start_date"
            min={today}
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
        <LimitedText id={`lr-${uid}`} name="reason" defaultValue={v.reason} max={REASON_MAX} required aria-invalid={Boolean(errors.reason)} />
      </Field>
      <PreviewPanel preview={preview} loading={previewing} />
      <p className="hint-line" style={{ marginBottom: 10 }}>
        Only your scheduled working days count; your non-working days and company holidays are not deducted. Your balance and overlapping requests are checked again when you submit. {approver.blocked ? null : approver.sentence}
      </p>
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
      <div className="row form-actions">
        {isPendingEdit ? (
          <button className="btn primary" type="submit" name="intent" value={'edit_pending' satisfies LeaveIntent} disabled={pending || approver.blocked || expired} aria-busy={pending || undefined}>
            {pending ? 'Saving…' : 'Save changes'}
          </button>
        ) : (
          <>
            <button className="btn primary" type="submit" name="intent" value={(mode === 'changes' ? 'resubmit' : 'submit') satisfies LeaveIntent} disabled={pending || approver.blocked} aria-busy={pending || undefined}>
              {pending ? 'Sending…' : mode === 'changes' ? 'Resubmit for approval' : 'Submit request'}
            </button>
            <button className="btn" type="submit" name="intent" value={'draft' satisfies LeaveIntent} disabled={pending}>Save as draft</button>
          </>
        )}
        {id && <Link className="btn" href="/leave">{isPendingEdit ? 'Close' : 'Cancel'}</Link>}
      </div>
    </form>
  )
}

/** Read-only summary of what the request would consume (never decides anything). */
function PreviewPanel({ preview, loading }: { preview: LeavePreview | null; loading: boolean }) {
  if (!preview) return loading ? <p className="hint-line muted" aria-live="polite">Calculating working days…</p> : null
  if (!preview.ok) return preview.error ? <Notice kind="warn">{preview.error}</Notice> : null
  const over = (preview.years ?? []).filter((y) => !y.unlimited && (y.remaining_after ?? 0) < 0)
  return (
    <div className="leave-preview" aria-live="polite">
      <p className="sm" style={{ margin: 0 }}>
        <b>{n1(preview.days ?? 0)} working day{preview.days === 1 ? '' : 's'}</b> in your schedule
        {loading ? <span className="muted xs"> · updating…</span> : null}
      </p>
      {preview.zeroSession && <p className="ferr sm">This session has no scheduled working time in your schedule, so it cannot be taken as half-day leave.</p>}
      {(preview.nonWorking?.length ?? 0) > 0 && <p className="muted xs" style={{ margin: '4px 0 0' }}>Not counted — your non-working days: {preview.nonWorking!.length}</p>}
      {(preview.holidays?.length ?? 0) > 0 && (
        <p className="muted xs" style={{ margin: '4px 0 0' }}>Not counted — company holidays: {preview.holidays!.map((h) => `${h.name} (${h.date})`).join(', ')}</p>
      )}
      <ul className="list" style={{ marginTop: 6 }}>
        {(preview.years ?? []).map((y) => (
          <li className="li" key={y.year}>
            <div className="grow sm">
              {y.year}: {n1(y.requested)} day{y.requested === 1 ? '' : 's'} requested
              {y.unlimited ? ' · no annual limit for this type' : ` · ${n1(y.allocated ?? 0)} allowed, ${n1(y.approved)} approved, ${n1(y.pending)} pending · ${n1(y.remaining_after ?? 0)} left after this request`}
            </div>
          </li>
        ))}
      </ul>
      {over.length > 0 && <p className="ferr sm" role="alert">Not enough balance in {over.map((y) => y.year).join(' and ')}. Submitting will be refused; you can still save a draft.</p>}
      {preview.clashError && <p className="muted xs">{preview.clashError}</p>}
      {preview.clash && preview.clash.affected > 0 && (
        <p className="sm" style={{ margin: '6px 0 0' }}>
          Heads-up: {preview.clash.affected} colleague{preview.clash.affected === 1 ? '' : 's'} on your team {preview.clash.affected === 1 ? 'is' : 'are'} off or awaiting approval on these dates
          {' '}({preview.clash.members.map((m) => `${m.name}, ${fmtRange(m.start_date, m.end_date)}${m.status === 'pending' ? ' — pending' : ''}`).join('; ')}). This never blocks your request.
        </p>
      )}
      {preview.clash && preview.clash.affected === 0 && <p className="muted xs" style={{ margin: '4px 0 0' }}>No one else on your team is off on these dates.</p>}
    </div>
  )
}
