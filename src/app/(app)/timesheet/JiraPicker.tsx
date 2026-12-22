'use client'

import { useEffect, useRef, useState } from 'react'

type Issue = { key: string; summary: string }

/**
 * Optional helper above the Task box: search Jira, click an issue, and its key and title are
 * typed into the Task field for you. Shown only when the administrator has connected Jira.
 */
export default function JiraPicker({ taskInputId }: { taskInputId: string }) {
  const [q, setQ] = useState('')
  const [issues, setIssues] = useState<Issue[]>([])
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const seq = useRef(0)

  useEffect(() => {
    if (q.trim().length < 2) { setIssues([]); setError(''); return }
    const mine = ++seq.current
    const t = setTimeout(async () => {
      setBusy(true)
      try {
        const res = await fetch(`/api/jira/search?q=${encodeURIComponent(q.trim())}`, { cache: 'no-store' })
        const body = (await res.json()) as { issues?: Issue[]; error?: string }
        if (mine !== seq.current) return
        if (!res.ok) { setIssues([]); setError(body.error ?? 'Jira could not search right now.') }
        else { setIssues(body.issues ?? []); setError('') }
      } catch {
        if (mine === seq.current) setError('Could not reach Jira.')
      } finally {
        if (mine === seq.current) setBusy(false)
      }
    }, 350)
    return () => clearTimeout(t)
  }, [q])

  function pick(i: Issue) {
    const input = document.getElementById(taskInputId) as HTMLInputElement | null
    if (input) {
      // set the value the way a person typing would, so the form's own checks see it
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set?.call(input, `${i.key} ${i.summary}`.slice(0, 200))
      input.dispatchEvent(new Event('input', { bubbles: true }))
      input.focus()
    }
    setQ('')
    setIssues([])
  }

  return (
    <div className="jira-picker">
      <label htmlFor={`${taskInputId}-jira`} className="sm"><b>Pick from Jira</b> <span className="muted">(optional)</span></label>
      <input id={`${taskInputId}-jira`} type="search" value={q} onChange={(e) => setQ(e.target.value)} onKeyDown={(e) => { if (e.key === 'Enter') e.preventDefault() }} placeholder="Issue key or words, e.g. ABC-123 or login" autoComplete="off" maxLength={80} />
      {busy && <div className="muted xs" role="status">Searching…</div>}
      {error && <div className="xs" role="alert" style={{ color: 'var(--bad, #b42318)' }}>{error}</div>}
      {issues.length > 0 && (
        <ul className="jira-results" style={{ listStyle: 'none', margin: '4px 0 0', padding: 0 }}>
          {issues.map((i) => (
            <li key={i.key}>
              <button type="button" className="btn s ghost" style={{ textAlign: 'left', width: '100%' }} onClick={() => pick(i)}>
                <b>{i.key}</b> {i.summary}
              </button>
            </li>
          ))}
        </ul>
      )}
    </div>
  )
}
