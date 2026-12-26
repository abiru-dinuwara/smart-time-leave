'use client'

import Link from 'next/link'
import { useActionState, useEffect, useRef, useState, type FormEvent } from 'react'
import { Field, Notice } from '@/components/ui'
import LimitedText from '@/components/LimitedText'
import type { Project } from '@/lib/types'
import {
  BREAK_MAX_MIN,
  DESCRIPTION_MAX,
  TASK_MAX,
  focusFirstInvalid,
  hasErrors,
  initialFormState,
  readTimeEntry,
  validateTimeEntry,
  type FieldErrors,
} from '@/lib/validation'
import { saveEntry } from './actions'
import JiraPicker from './JiraPicker'

export interface EntryFormValues {
  id?: string
  project_id: string
  task: string
  description: string
  start_time: string
  end_time: string
  break_min: string
  /** Explanation for work outside the project's planned dates (update 0013). */
  outside_dates_note?: string
}

/**
 * Add / edit one time entry. The date is shown but cannot be chosen: the server
 * assigns it. Errors are shown under each field, both from the instant browser
 * check and from the server.
 */
export default function EntryForm({
  projects,
  dateLabel,
  sheetDate,
  entry,
  others,
  cancelHref,
  jira,
}: {
  projects: Pick<Project, 'id' | 'code' | 'name'>[]
  dateLabel: string
  /** Only sent when correcting a day the manager sent back; otherwise the server uses today. */
  sheetDate?: string
  entry?: EntryFormValues
  /** Other entries of the same day, for the instant overlap check. */
  others: { start_time: string; end_time: string }[]
  cancelHref?: string
  /** True when the administrator has connected Jira: shows the optional task picker. */
  jira?: boolean
}) {
  const [state, action, pending] = useActionState(saveEntry, initialFormState)
  const [clientErrors, setClientErrors] = useState<FieldErrors>({})
  // once the browser has checked the form, keep its errors in sync with what is typed
  const [checked, setChecked] = useState(false)
  const errors: FieldErrors = checked ? clientErrors : state.errors
  const v = state.values ?? entry ?? { project_id: projects.length === 1 ? projects[0].id : '', task: '', description: '', start_time: '', end_time: '', break_min: '0' }
  const uid = entry?.id ?? 'new'
  // BUG-005: the explanation box appears when the server warns that the date is outside the
  // project's planned dates, or when the entry already has an explanation.
  const noteError = checked ? undefined : state.errors.outside_dates_note
  const showOutsideNote = Boolean(state.errors.outside_dates_note || v.outside_dates_note)

  const check = (form: HTMLFormElement) => validateTimeEntry(readTimeEntry(new FormData(form)), others).errors
  const formRef = useRef<HTMLFormElement>(null)
  // after a refused save, put the cursor on the first field to fix
  useEffect(() => {
    if (hasErrors(state.errors)) focusFirstInvalid(formRef.current, state.errors)
  }, [state.errors])

  function onSubmit(e: FormEvent<HTMLFormElement>) {
    const found = check(e.currentTarget)
    setClientErrors(found)
    setChecked(true)
    if (hasErrors(found)) {
      e.preventDefault()
      focusFirstInvalid(e.currentTarget, found)
    }
  }

  function onChange(e: FormEvent<HTMLFormElement>) {
    // re-check after every change when errors are visible, so fixed fields clear immediately
    if (checked || hasErrors(state.errors)) {
      setClientErrors(check(e.currentTarget))
      setChecked(true)
    }
  }

  return (
    <form ref={formRef} action={action} onSubmit={onSubmit} onChange={onChange} noValidate key={state.attempt} aria-busy={pending}>
      {entry?.id && <input type="hidden" name="id" value={entry.id} />}
      {sheetDate && <input type="hidden" name="sheet_date" value={sheetDate} />}
      {state.message && !checked && <Notice kind={state.errors.outside_dates_note ? 'warn' : 'bad'}>{state.message}</Notice>}
      <div className="frow">
        <Field label="Work date" hint="Set automatically" required htmlFor={`d-${uid}`}>
          <input id={`d-${uid}`} value={dateLabel} readOnly aria-readonly="true" />
        </Field>
        <Field label="Project" required error={errors.project_id} htmlFor={`p-${uid}`}>
          <select id={`p-${uid}`} name="project_id" defaultValue={v.project_id} required aria-invalid={Boolean(errors.project_id)}>
            <option value="" disabled>Choose…</option>
            {projects.map((p) => <option key={p.id} value={p.id}>{p.code} — {p.name}</option>)}
          </select>
        </Field>
        <Field label="Task" required error={errors.task} htmlFor={`t-${uid}`}>
          <input id={`t-${uid}`} name="task" defaultValue={v.task} placeholder="e.g. Code review" required aria-invalid={Boolean(errors.task)} />
        </Field>
      </div>
      {jira && <JiraPicker taskInputId={`t-${uid}`} />}
      <div className="frow">
        <Field label="Start time" required error={errors.start_time} htmlFor={`s-${uid}`}>
          <input id={`s-${uid}`} type="time" name="start_time" defaultValue={v.start_time} required aria-invalid={Boolean(errors.start_time)} />
        </Field>
        <Field label="End time" required error={errors.end_time} htmlFor={`e-${uid}`}>
          <input id={`e-${uid}`} type="time" name="end_time" defaultValue={v.end_time} required aria-invalid={Boolean(errors.end_time)} />
        </Field>
        <Field label="Break (minutes)" required hint="Enter 0 if you took no break" error={errors.break_min} htmlFor={`b-${uid}`}>
          <input id={`b-${uid}`} type="number" name="break_min" min={0} max={BREAK_MAX_MIN} step={1} defaultValue={v.break_min} required aria-invalid={Boolean(errors.break_min)} />
        </Field>
      </div>
      <Field label="Work description" required error={errors.description} htmlFor={`w-${uid}`}>
        <LimitedText id={`w-${uid}`} name="description" defaultValue={v.description} max={DESCRIPTION_MAX} placeholder="What did you work on?" required aria-invalid={Boolean(errors.description)} />
      </Field>
      {showOutsideNote && (
        <Field
          label="Why is this work outside the planned project dates?"
          required
          hint="Your project manager will be notified to review it"
          error={noteError}
          htmlFor={`o-${uid}`}
        >
          <LimitedText id={`o-${uid}`} name="outside_dates_note" defaultValue={v.outside_dates_note ?? ''} max={300} placeholder="e.g. The client moved the kick-off forward" required aria-invalid={Boolean(noteError)} />
        </Field>
      )}
      <div className="row form-actions">
        <button className="btn primary" type="submit" disabled={pending} aria-busy={pending || undefined}>
          {pending ? 'Saving…' : entry?.id ? 'Save changes' : 'Add entry'}
        </button>
        {cancelHref && <Link className="btn" href={cancelHref}>Cancel</Link>}
      </div>
    </form>
  )
}
