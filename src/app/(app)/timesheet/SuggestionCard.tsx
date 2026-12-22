'use client'

import { useActionState, useEffect, useRef, useState, type FormEvent } from 'react'
import { Badge, Field, Notice, Tag } from '@/components/ui'
import LimitedText from '@/components/LimitedText'
import SubmitButton from '@/components/SubmitButton'
import { fmtMinutes } from '@/lib/shared/dates'
import { projectChoices } from '@/lib/suggestions/review'
import { BREAK_MAX_MIN, DESCRIPTION_MAX, focusFirstInvalid, hasErrors, initialFormState, readTimeEntry, validateTimeEntry, type FieldErrors } from '@/lib/shared/validation'
import { acceptSuggestion, dismissSuggestion } from './actions'

type P = { id: string; code: string; name: string }

export interface SuggestionView {
  id: string
  title: string
  project: P | null
  candidates: P[]
  task: string
  description: string
  dateLabel: string
  /** null for a Jira ACTIVITY item: Jira records no duration, so the person enters the times. */
  start: string | null
  end: string | null
  durationMin: number | null
  source: 'google_calendar' | 'jira'
  kind: 'meeting' | 'worklog' | 'activity'
  issueKey: string | null
  /** Accepting is refused until the person fixes this (leave or another entry / suggestion overlaps). */
  blocked: boolean
  warnings: { level: 'block' | 'warn'; text: string }[]
}

/**
 * One suggested entry. Accept adds a DRAFT entry (never submitted); Edit opens the full entry form pre-filled;
 * Dismiss removes it for good. Duration is always labelled "suggested": it comes from the calendar, not from a clock-in.
 */
export default function SuggestionCard({ s, projects, others, returnPath, canAdd = true }: { s: SuggestionView; projects: P[]; others: { start_time: string; end_time: string }[]; returnPath: string; canAdd?: boolean }) {
  const [state, action, pending] = useActionState(acceptSuggestion, initialFormState)
  const needsTimes = s.start === null || s.end === null
  const [editing, setEditing] = useState(needsTimes)
  const [clientErrors, setClientErrors] = useState<FieldErrors>({})
  const [checked, setChecked] = useState(false)
  const formRef = useRef<HTMLFormElement>(null)
  const needsNote = Boolean(state.errors.outside_dates_note)
  const open = editing || needsNote
  const errors: FieldErrors = checked ? clientErrors : state.errors
  const v = state.values ?? { project_id: s.project?.id ?? '', task: s.task, description: s.description, start_time: s.start ?? '', end_time: s.end ?? '', break_min: '0', outside_dates_note: '' }
  const list = projectChoices(projects, s.candidates)
  const uid = `sg-${s.id}`

  useEffect(() => { if (hasErrors(state.errors)) focusFirstInvalid(formRef.current, state.errors) }, [state.errors])

  function onSubmit(e: FormEvent<HTMLFormElement>) {
    if (!open) return
    const found = validateTimeEntry(readTimeEntry(new FormData(e.currentTarget)), others).errors
    setClientErrors(found); setChecked(true)
    if (hasErrors(found)) { e.preventDefault(); focusFirstInvalid(e.currentTarget, found) }
  }

  return (
    <article className={`sug-card${s.blocked ? ' is-blocked' : ''}`} aria-labelledby={`${uid}-t`}>
      <div className="sug-top">
        <div>
          <h3 id={`${uid}-t`} className="sug-title">{s.title}</h3>
          <div className="row tight">
            <Badge label={s.source === 'jira' ? (s.kind === 'activity' ? 'Source: Jira Activity' : 'Source: Jira Worklog') : 'Source: Google Calendar'} tone="blue" icon={false} />
            {s.issueKey && <Tag>{s.issueKey}</Tag>}
            <Badge label="Pending review" tone="amber" icon={false} />
          </div>
        </div>
        <div className="right">
          {s.durationMin === null ? (
            <><strong>Duration: Requires employee confirmation</strong>
              <div className="muted xs">Jira does not record how long this took</div></>
          ) : (
            <><strong>{fmtMinutes(s.durationMin)}</strong> <span className="muted sm">suggested</span>
              <div className="muted xs">{s.source === 'jira' ? 'From the Jira worklog, not verified' : 'From the calendar times, not verified'}</div></>
          )}
        </div>
      </div>

      <p className="sm" style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}><span className="muted">Work description:</span> {s.description}</p>

      {s.source === 'google_calendar' && <Notice kind="info">A calendar event is not proof of work. Accept only if it was work you actually performed; dismiss personal events. {s.project ? 'Project suggested from calendar title matching.' : 'Choose the correct project only after checking this activity.'}</Notice>}
      <div className="sug-meta">
        <span><span className="muted">Project:</span> {s.project ? <><Tag>{s.project.code}</Tag> {s.project.name}</> : <b>{s.candidates.length > 1 ? 'Several match — choose one' : 'Not found — choose one'}</b>}</span>
        <span><span className="muted">Date:</span> {s.dateLabel}</span>
        <span><span className="muted">Time:</span> {s.start && s.end ? `${s.start}–${s.end}` : 'Not recorded in Jira — enter it below'}</span>
        <span><span className="muted">Task:</span> {s.task}</span>
      </div>

      {s.warnings.length > 0 && (
        <ul className="sug-warn" aria-label="Things to check">
          {s.warnings.map((w, i) => <li key={i} className={w.level === 'block' ? 'blk' : 'wrn'}>{w.level === 'block' ? 'Resolve first: ' : 'Check: '}{w.text}</li>)}
        </ul>
      )}
      {state.message && !checked && <Notice kind={needsNote ? 'warn' : 'bad'}>{state.message}</Notice>}

      <form ref={formRef} action={action} onSubmit={onSubmit} onChange={() => { if (checked) setClientErrors(validateTimeEntry(readTimeEntry(new FormData(formRef.current!)), others).errors) }} noValidate key={state.attempt} aria-busy={pending}>
        <input type="hidden" name="suggestion_id" value={s.id} />
        <input type="hidden" name="mode" value={open ? 'edit' : 'accept'} />
        {!canAdd ? <p className="muted sm">Review only. Suggestions can be added to an editable draft or a day returned for changes.</p> : open ? (
          <div className="sug-edit">
            <div className="frow">
              <Field label="Project" required error={errors.project_id} htmlFor={`${uid}-p`}>
                <select id={`${uid}-p`} name="project_id" defaultValue={v.project_id} required>
                  <option value="" disabled>Choose…</option>
                  {projects.map((p) => <option key={p.id} value={p.id}>{p.code} — {p.name}</option>)}
                </select>
              </Field>
              <Field label="Task" required error={errors.task} htmlFor={`${uid}-k`}>
                <input id={`${uid}-k`} name="task" defaultValue={v.task} required />
              </Field>
            </div>
            <div className="frow">
              <Field label="Start time" required error={errors.start_time} htmlFor={`${uid}-s`}>
                <input id={`${uid}-s`} type="time" name="start_time" defaultValue={v.start_time} required />
              </Field>
              <Field label="End time" required error={errors.end_time} htmlFor={`${uid}-e`}>
                <input id={`${uid}-e`} type="time" name="end_time" defaultValue={v.end_time} required />
              </Field>
              <Field label="Break (minutes)" required hint="0 if none" error={errors.break_min} htmlFor={`${uid}-b`}>
                <input id={`${uid}-b`} type="number" name="break_min" min={0} max={BREAK_MAX_MIN} step={1} defaultValue={v.break_min} required />
              </Field>
            </div>
            <Field label="Work description" required error={errors.description} htmlFor={`${uid}-d`}>
              <LimitedText id={`${uid}-d`} name="description" defaultValue={v.description} max={DESCRIPTION_MAX} required />
            </Field>
            {(needsNote || v.outside_dates_note) && (
              <Field label="Why is this work outside the planned project dates?" required error={state.errors.outside_dates_note} hint="Your project manager will be notified to review it" htmlFor={`${uid}-o`}>
                <LimitedText id={`${uid}-o`} name="outside_dates_note" defaultValue={v.outside_dates_note ?? ''} max={300} required />
              </Field>
            )}
            <div className="sug-actions">
              <SubmitButton pendingLabel="Saving…">Save as draft entry</SubmitButton>
              {!needsTimes && <button type="button" className="btn" onClick={() => { setEditing(false); setChecked(false) }}>Cancel edit</button>}
            </div>
          </div>
        ) : (
          <div className="sug-actions">
            {!s.project && (
              <Field label="Project" required error={errors.project_id} htmlFor={`${uid}-q`}>
                <select id={`${uid}-q`} name="project_id" defaultValue="" required>
                  <option value="" disabled>Choose…</option>
                  {list.map((p) => <option key={p.id} value={p.id}>{p.code} — {p.name}</option>)}
                </select>
              </Field>
            )}
            <SubmitButton pendingLabel="Adding…" disabled={s.blocked || needsTimes}>Accept</SubmitButton>
            <button type="button" className="btn" onClick={() => setEditing(true)}>Edit</button>
          </div>
        )}
      </form>
      {!open && (
        <form action={dismissSuggestion} className="sug-actions">
          <input type="hidden" name="suggestion_id" value={s.id} />
          <input type="hidden" name="return_path" value={returnPath} />
          <SubmitButton className="btn ghost s" pendingLabel="Dismissing…">Dismiss</SubmitButton>
        </form>
      )}
    </article>
  )
}
