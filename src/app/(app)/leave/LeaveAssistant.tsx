'use client'

import { useState, useTransition, type ChangeEvent, type FormEvent } from 'react'
import { Notice } from '@/components/ui'
import type { Answers, LeaveDraft, ParseResult, Question } from '@/lib/leave-assist/parse'
import { interpretLeave } from './assist-actions'

/**
 * "Describe your leave" box above the leave form.
 * - exact dates      → shows them; "Use these dates" copies them into the form below
 * - missing/unclear  → asks, with one-tap answers (never guesses)
 * - impossible       → explains why and suggests an alternative
 * Nothing is saved here: the employee still reviews the form and presses Submit.
 */
export default function LeaveAssistant({ onUse }: { onUse: (draft: LeaveDraft) => void }) {
  const [text, setText] = useState('')
  const [answers, setAnswers] = useState<Answers>({})
  const [result, setResult] = useState<ParseResult | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [used, setUsed] = useState(false)
  const [pending, start] = useTransition()

  function run(next: Answers) {
    setAnswers(next)
    setError(null)
    setUsed(false)
    start(async () => {
      try {
        const r = await interpretLeave(text, next as Record<string, string>)
        if (r.kind === 'error') { setError(r.message); setResult(null) }
        else setResult(r)
      } catch {
        setError('Could not check that right now. You can still fill in the form below.')
      }
    })
  }

  function onSubmit(e: FormEvent) {
    e.preventDefault()
    run({}) // new text → start over
  }

  return (
    <div style={{ marginBottom: 18 }}>
      <form onSubmit={onSubmit} className="row" style={{ alignItems: 'flex-end', gap: 8 }}>
        <div className="grow" style={{ flex: 1, minWidth: 220 }}>
          <label htmlFor="leave-assist" className="sm"><b>Describe your leave</b> <span className="muted">(optional)</span></label>
          <input
            id="leave-assist"
            value={text}
            maxLength={300}
            onChange={(e: ChangeEvent<HTMLInputElement>) => { setText(e.target.value); setResult(null); setError(null) }}
            placeholder='e.g. "annual leave next Friday" or "2 days after the PAY deadline"'
            style={{ width: '100%' }}
          />
        </div>
        <button className="btn" type="submit" disabled={!text.trim() || pending}>{pending ? 'Checking…' : 'Check dates'}</button>
      </form>

      {error && <div style={{ marginTop: 10 }}><Notice kind="bad">{error}</Notice></div>}

      {result?.kind === 'clarify' && (
        <div style={{ marginTop: 10 }}>
          <Notice kind="warn" title="I need a bit more detail">
            {result.understood.length > 0 && <p className="sm muted">Understood so far: {result.understood.join(', ')}</p>}
            {result.questions.map((q) => (
              <QuestionRow key={q.id} q={q} disabled={pending} onAnswer={(v) => run({ ...answers, [q.id]: v })} />
            ))}
          </Notice>
        </div>
      )}

      {result?.kind === 'confirm' && (
        <div style={{ marginTop: 10 }}>
          <Notice kind={used ? 'ok' : 'info'} title={used ? 'Copied into the form below. Check it, add a reason and submit.' : 'Is this right?'}>
            <p><b>{result.summary}</b></p>
            {result.notes.map((n) => <p key={n} className="sm muted">{n}</p>)}
            <div className="row tight" style={{ marginTop: 8, flexWrap: 'wrap', gap: 6 }}>
              <button type="button" className="btn s primary" disabled={pending} onClick={() => { onUse(result.draft); setUsed(true) }}>
                Use these dates
              </button>
              {result.alternatives.map((a) => (
                <button key={a.label} type="button" className="btn s" disabled={pending} onClick={() => run(a.answers)}>{a.label}</button>
              ))}
            </div>
          </Notice>
        </div>
      )}

      {result?.kind === 'reject' && (
        <div style={{ marginTop: 10 }}>
          <Notice kind="bad" title={result.reason}>{result.suggestion}</Notice>
        </div>
      )}
    </div>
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
        <input type="date" aria-label={q.text} disabled={disabled} style={{ marginTop: 4 }} onChange={(e: ChangeEvent<HTMLInputElement>) => e.target.value && onAnswer(e.target.value)} />
      )}
    </div>
  )
}
