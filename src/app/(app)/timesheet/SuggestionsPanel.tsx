import Link from 'next/link'
import { Icon } from '@/components/Icon'
import SubmitButton from '@/components/SubmitButton'
import { Empty, Notice } from '@/components/ui'
import type { AppContext } from '@/lib/auth'
import { fmtDate, fmtMinutes, fmtStamp, hhmm, toMin } from '@/lib/dates'
import { googleConfigStatus } from '@/lib/integrations/google/config'
import { suggestionWarnings, type DayContext } from '@/lib/suggestions/warnings'
import { getSuggestions } from './actions'
import SuggestionCard, { type SuggestionView } from './SuggestionCard'

type P = { id: string; code: string; name: string }
interface Row {
  id: string; event_title: string; suggested_project_id: string | null; candidate_project_ids: string[]; task: string; description: string
  work_date: string; start_time: string; end_time: string; suggested_duration_minutes: number; self_response: string | null; status: 'pending' | 'accepted' | 'dismissed'
  source_change: { kind?: string; title?: string; start?: string; end?: string } | null
}

/**
 * "Suggested entries" on My Timesheet: meetings from the person's own Google Calendar, waiting for their review.
 * Employees without a connected account see only a short hint; the manual workflow is untouched.
 */
export default async function SuggestionsPanel({
  ctx, date, selfPath, editable, projects, entries,
}: {
  ctx: AppContext; date: string; selfPath: string; editable: boolean; projects: P[]
  entries: { start_time: string; end_time: string }[]
}) {
  const { supabase, profile, org, today } = ctx
  if (!googleConfigStatus(process.env).ok) return null // not set up on this server: nothing to show
  const { data: conn, error } = await supabase.from('calendar_connections')
    .select('connection_status, last_synced_at').eq('user_id', profile.id).eq('provider', 'google_calendar').maybeSingle()
  if (error) return null // update 0019 not applied yet: hide quietly

  if (!conn) {
    return (
      <section className="card mb" aria-labelledby="sug-h">
        <div className="ch"><h2 id="sug-h"><Icon name="calendar" size={18} /> Suggested entries</h2></div>
        <p className="muted">Save time: connect your Google Calendar once and get suggestions for the meetings you attended. You review every suggestion; nothing is added or submitted automatically. <Link href="/profile">Connect in My Profile</Link></p>
      </section>
    )
  }
  const c = conn as { connection_status: string; last_synced_at: string | null }
  const [rowsRes, ctxRes] = await Promise.all([
    supabase.from('timesheet_suggestions')
      .select('id, event_title, suggested_project_id, candidate_project_ids, task, description, work_date, start_time, end_time, suggested_duration_minutes, self_response, status, source_change')
      .eq('user_id', profile.id).eq('work_date', date).in('status', ['pending', 'accepted', 'dismissed']).order('start_time'),
    supabase.rpc('timesheet_day_context', { p_date: date }),
  ])
  const rows = (rowsRes.data ?? []) as Row[]
  const day = (ctxRes.data ?? null) as DayContext | null
  const pending = rows.filter((r) => r.status === 'pending')
  const accepted = rows.filter((r) => r.status === 'accepted')
  const dismissed = rows.filter((r) => r.status === 'dismissed').length
  const byId = new Map(projects.map((p) => [p.id, p]))
  const label = fmtDate(date, { weekday: 'short', day: 'numeric', month: 'short' })

  const views: SuggestionView[] = pending.map((r) => {
    const w = suggestionWarnings(r, day, entries, pending)
    return {
      id: r.id, title: r.event_title || '(No title)', project: r.suggested_project_id ? byId.get(r.suggested_project_id) ?? null : null,
      candidates: r.candidate_project_ids.map((id) => byId.get(id)).filter((p): p is P => Boolean(p)),
      task: r.task, description: r.description, dateLabel: label, start: hhmm(r.start_time), end: hhmm(r.end_time), durationMin: r.suggested_duration_minutes,
      blocked: w.some((x) => x.level === 'block' && x.code !== 'no_project' && x.code !== 'ambiguous_project'),
      warnings: w.map(({ level, text }) => ({ level, text })),
    }
  })

  return (
    <section className="card flush mb" aria-labelledby="sug-h">
      <div className="ch">
        <h2 id="sug-h"><Icon name="calendar" size={18} /> Suggested entries</h2>
        {c.connection_status === 'active' && (
          <form action={getSuggestions} className="row">
            <input type="hidden" name="date" value={date} />
            <input type="hidden" name="return_path" value={selfPath} />
            <SubmitButton className="btn" pendingLabel="Getting suggestions…" disabled={!editable || date > today}>Get Suggestions</SubmitButton>
          </form>
        )}
      </div>

      {c.connection_status !== 'active' ? (
        <div className="sug-foot"><Notice kind="warn" title="Reconnect Google Calendar">Your Google authorisation is no longer valid. <Link href="/profile">Reconnect in My Profile</Link> to get suggestions again.</Notice></div>
      ) : (
        <>
          <p className="hint-line sug-foot">
            Finished meetings from your primary Google Calendar on {label}, shown for your review. Durations are suggested from the calendar times, not verified. Nothing is added or submitted until you accept.
            {c.last_synced_at ? ` Last synced ${fmtStamp(c.last_synced_at, org.timezone)}.` : ''}
          </p>
          {!editable && <div className="sug-foot"><Notice kind="info">This day can no longer be edited, so new suggestions cannot be added to it.</Notice></div>}
          {views.length === 0 && accepted.length === 0 ? (
            <Empty title="No suggestions yet">{c.last_synced_at ? 'Click Get Suggestions to check your calendar again. Dismissed meetings are not suggested again.' : 'Click Get Suggestions to look for meetings you attended on this day.'}</Empty>
          ) : (
            <div className="sug-list">
              {views.map((v) => (
                <SuggestionCard key={v.id} s={v} projects={projects} returnPath={selfPath}
                  others={[...entries, ...pending.filter((p) => p.id !== v.id).map((p) => ({ start_time: p.start_time, end_time: p.end_time }))]} />
              ))}
              {accepted.map((r) => (
                <div key={r.id} className="sug-card" aria-label="Accepted suggestion">
                  <div className="sug-top">
                    <div><b>{r.event_title}</b> <span className="muted sm">{hhmm(r.start_time)}–{hhmm(r.end_time)} · {fmtMinutes(toMin(r.end_time) - toMin(r.start_time))}</span></div>
                    <span className="badge b-green">Added to your draft</span>
                  </div>
                  {r.source_change && (
                    <ul className="sug-warn"><li className="wrn">{r.source_change.kind === 'cancelled'
                      ? 'This meeting is no longer in your calendar (cancelled, declined or moved). Your timesheet entry was not changed.'
                      : `This meeting changed in your calendar${r.source_change.start ? ` (now ${r.source_change.start}–${r.source_change.end})` : ''}. Your timesheet entry was not changed; edit it yourself if needed.`}</li></ul>
                  )}
                </div>
              ))}
            </div>
          )}
          {dismissed > 0 && <p className="hint-line sug-foot">{dismissed} dismissed suggestion{dismissed === 1 ? '' : 's'} on this day will not be shown again.</p>}
        </>
      )}
    </section>
  )
}
