'use client'

import { useRef, useState, useTransition, type ChangeEvent, type FormEvent } from 'react'
import { Notice } from '@/components/ui'
import type { Answers, LeaveDraft, ParseResult, Question, YearBalance } from '@/lib/leave-assist/parse'
import { fmtDate } from '@/lib/shared/dates'
import { interpretLeave } from './assist-actions'

/**
 * "Describe your leave" box above the leave form.
 * - exact dates      → shows them with the project event used and each year's balance;
 *                      "Use these dates" copies them into the form below
 * - missing/unclear  → asks, with one-tap answers or a date picker (never guesses)
 * - impossible       → explains why and suggests an alternative
 * Nothing is saved here: the employee still reviews the form and presses Submit.
 *
 * Stale answers: every answer is sent together with the exact text it was asked about (a snapshot)
 * and the key the server returned for that text. Editing the text throws away the shown result and
 * any answers, and an answer that arrives late for older text is ignored.
 */
type Shown = { snapshot: string; key: string; answers: Answers; result: ParseResult }

export default function LeaveAssistant({ onUse }: { onUse: (draft: LeaveDraft) => void }) {
  const [text, setText] = useState('')
  const [shown, setShown] = useState<Shown | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [used, setUsed] = useState(false)
  const [pending, start] = useTransition()
  const seq = useRef(0)

  /** Asks the server about `snapshot` (never the live input) with `answers` given for that same text. */
  function run(snapshot: string, answers: Answers, key: string | undefined) {
    const mine = ++seq.current
    setError(null)
    setUsed(false)
    start(async () => {
      try {
        const r = await interpretLeave(snapshot, answers, key)
        if (mine !== seq.current) return // the text changed, or a newer check started: drop this answer
        if (r.kind === 'error') { setError(r.message); setShown(null) }
        else setShown({ snapshot, key: r.key, answers, result: r })
      } catch {
        if (mine !== seq.current) return
        setError('Could not check that right now. You can still fill in the form below.')
        setShown(null)
      }
    })
  }

  function onSubmit(e: FormEvent) {
    e.preventDefault()
    run(text, {}, undefined) // new text → start over, no old answers
  }

  function answer(s: Shown, id: string, value: string) {
    run(s.snapshot, { ...s.answers, [id]: value }, s.key)
  }

  const result = shown?.result
  const ready = result?.kind === 'confirm' && result.draft.end_date >= result.draft.start_date

  return (
    <div style={{ marginBottom: 18 }}>
      <form onSubmit={onSubmit} className="row" style={{ alignItems: 'flex-end', gap: 8 }}>
        <div className="grow" style={{ flex: 1, minWidth: 220 }}>
          <label htmlFor="leave-assist" className="sm"><b>Describe your leave</b> <span className="muted">(optional)</span></label>
          <input
            id="leave-assist"
            value={text}
            maxLength={300}
            onChange={(e: ChangeEvent<HTMLInputElement>) => {
              seq.current++ // anything still on its way belongs to the old text
              setText(e.target.value)
              setShown(null)
              setError(null)
              setUsed(false)
            }}
            placeholder='e.g. "annual leave next Friday" or "2 days after the PAY deadline"'
            style={{ width: '100%' }}
          />
        </div>
        <button className="btn" type="submit" disabled={!text.trim() || pending}>{pending ? 'Checking…' : 'Check dates'}</button>
      </form>

      {error && <div style={{ marginTop: 10 }}><Notice kind="bad">{error} The leave form below still works.</Notice></div>}

      {shown && result?.kind === 'clarify' && (
        <div style={{ marginTop: 10 }}>
          <Notice kind="warn" title="I need a bit more detail">
            {result.understood.length > 0 && <p className="sm muted">Understood so far: {result.understood.join(', ')}</p>}
            {result.questions.map((q) => (
              <QuestionRow key={`${q.id}:${q.text}`} q={q} disabled={pending} onAnswer={(v) => answer(shown, q.id, v)} />
            ))}
          </Notice>
        </div>
      )}

      {shown && result?.kind === 'confirm' && (
        <div style={{ marginTop: 10 }}>
          <Notice kind={used ? 'ok' : 'info'} title={used ? 'Copied into the form below. Check it, add a reason and submit.' : 'Is this right?'}>
            <p><b>{result.summary}</b></p>
            {result.event && (
              <p className="sm">
                Counted from <b>{result.event.code} · {result.event.name}</b> ({result.event.kindLabel}), {fmtDate(result.event.date)}.
              </p>
            )}
            {result.notes.map((n) => <p key={n} className="sm muted">{n}</p>)}
            {result.balance && <YearTable rows={result.balance} type={result.draft.type} />}
            <p className="sm muted" style={{ marginTop: 6 }}>
              This is a preview. When you submit, the days and balance are checked again and your approver decides.
            </p>
            <div className="row tight" style={{ marginTop: 8, flexWrap: 'wrap', gap: 6 }}>
              <button type="button" className="btn s primary" disabled={pending || !ready} onClick={() => { onUse(result.draft); setUsed(true) }}>
                Use these dates
              </button>
              {result.alternatives.map((a) => (
                <button key={a.label} type="button" className="btn s" disabled={pending} onClick={() => run(shown.snapshot, a.answers, shown.key)}>{a.label}</button>
              ))}
            </div>
          </Notice>
        </div>
      )}

      {shown && result?.kind === 'reject' && (
        <div style={{ marginTop: 10 }}>
          <Notice kind="bad" title={result.reason}>
            {result.suggestion}
            {result.balance && <YearTable rows={result.balance} type={undefined} />}
          </Notice>
        </div>
      )}
    </div>
  )
}

const n1 = (n: number) => String(Math.round(n * 10) / 10)

function YearTable({ rows, type }: { rows: YearBalance[]; type: string | undefined }) {
  return (
    <table className="sm" style={{ marginTop: 6, borderCollapse: 'collapse' }} aria-label={type ? `Days taken from each year (${type} leave)` : 'Days from each year'}>
      <thead>
        <tr>
          <th style={{ textAlign: 'left', paddingRight: 14 }}>Year</th>
          <th style={{ textAlign: 'right', paddingRight: 14 }}>This request</th>
          <th style={{ textAlign: 'right', paddingRight: 14 }}>Left after</th>
          <th style={{ textAlign: 'left' }} />
        </tr>
      </thead>
      <tbody>
        {rows.map((r) => (
          <tr key={r.year}>
            <td style={{ paddingRight: 14 }}>{r.year}</td>
            <td style={{ textAlign: 'right', paddingRight: 14 }}>{n1(r.requested)} day{r.requested === 1 ? '' : 's'}</td>
            <td style={{ textAlign: 'right', paddingRight: 14 }}>
              {r.unlimited || r.remainingAfter === null ? 'no limit' : `${n1(r.remainingAfter)} of ${n1(r.allocated ?? 0)}`}
            </td>
            <td>{r.enough ? '' : <b>not enough</b>}</td>
          </tr>
        ))}
      </tbody>
    </table>
  )
}

function QuestionRow({ q, onAnswer, disabled }: { q: Question; onAnswer: (v: string) => void; disabled: boolean }) {
  return (
    <div style={{ marginTop: 8 }}>
      <p className="sm">{q.text}</p>
      {q.kind === 'choice' ? (
        <div className="row tight" style={{ flexWrap: 'wrap', gap: 6, marginTop: 4 }}>
          {q.options!.map((o) => (
            <button key={o.value} type="button" className="btn s" disabled={disabled} onClick={() => onAnswer(o.value)}>{o.label}</button>
          ))}
        </div>
      ) : (
        <input
          type="date"
          aria-label={q.text}
          min={q.min}
          max={q.max}
          disabled={disabled}
          style={{ marginTop: 4 }}
          onChange={(e: ChangeEvent<HTMLInputElement>) => {
            const v = e.target.value
            if (!v || (q.min && v < q.min) || (q.max && v > q.max)) return // out of the allowed range: wait for a valid pick
            onAnswer(v)
          }}
        />
      )}
    </div>
  )
}
