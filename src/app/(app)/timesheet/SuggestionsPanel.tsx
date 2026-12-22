import Link from 'next/link'
import { Icon } from '@/components/Icon'
import SubmitButton from '@/components/SubmitButton'
import { Empty, Notice } from '@/components/ui'
import type { AppContext } from '@/lib/access/auth'
import { fmtDate, fmtMinutes, fmtStamp, hhmm, toMin } from '@/lib/shared/dates'
import { googleConfigStatus } from '@/lib/integrations/google/config'
import { jiraConfigStatus } from '@/lib/integrations/jira/config'
import { CALENDAR_ATTENDANCE_REVIEW } from '@/lib/integrations/types'
import { suggestionWarnings, type DayContext } from '@/lib/suggestions/warnings'
import { canAddSuggestion, sourceChangeText } from '@/lib/suggestions/review'
import { getSuggestions } from './actions'
import SuggestionCard, { type SuggestionView } from './SuggestionCard'

type P = { id: string; code: string; name: string }
interface Row {
  id: string; provider: 'google_calendar' | 'jira'; source_kind: 'meeting' | 'worklog' | 'activity'; issue_key: string | null
  event_title: string; suggested_project_id: string | null; candidate_project_ids: string[]; task: string; description: string
  work_date: string; start_time: string | null; end_time: string | null; suggested_duration_minutes: number | null; self_response: string | null; status: 'pending' | 'accepted' | 'dismissed'
  source_change: { kind?: string; title?: string; date?: string; start?: string; end?: string } | null
}
interface Conn { connection_status: string; last_synced_at: string | null; site_id?: string | null; site_name?: string | null }

const sourceName = (r: Pick<Row, 'provider' | 'source_kind'>) => r.provider === 'jira' ? (r.source_kind === 'activity' ? 'Jira Activity' : 'Jira Worklog') : 'Google Calendar'

/**
 * "Suggested entries" on My Timesheet: work activity from the person's own connected accounts (Google Calendar meetings,
 * Jira worklogs and Jira status changes), waiting for their review. One list, one Get Suggestions button, the person
 * chooses the sources. Employees without a connected account see only a short hint; the manual workflow is untouched.
 */
export default async function SuggestionsPanel({
  ctx, date, selfPath, editable, sheetStatus, projects, entries,
}: {
  ctx: AppContext; date: string; selfPath: string; editable: boolean; sheetStatus?: string | null; projects: P[]
  entries: { start_time: string; end_time: string }[]
}) {
  const { supabase, profile, org, today } = ctx
  const gOn = googleConfigStatus(process.env).ok
  const jOn = jiraConfigStatus(process.env).ok
  const unavailable = (text: string) => (
    <section className="card mb" aria-labelledby="sug-h">
      <div className="ch"><h2 id="sug-h"><Icon name="calendar" size={18} /> Suggested entries</h2></div>
      <Notice kind="warn">{text} <Link href="/profile">Check Connected accounts in My Profile</Link>. You can still add time manually.</Notice>
    </section>
  )
  if (!gOn && !jOn) return unavailable('Activity suggestions have not been set up for this application.')

  const read = async (provider: 'google_calendar' | 'jira'): Promise<Conn | null | 'missing'> => {
    const { data, error } = await supabase.from('calendar_connections')
      .select(provider === 'jira' ? 'connection_status, last_synced_at, site_id, site_name' : 'connection_status, last_synced_at')
      .eq('user_id', profile.id).eq('provider', provider).maybeSingle()
    if (error) return 'missing'
    return (data as Conn | null) ?? null
  }
  const [gRaw, jRaw] = await Promise.all([gOn ? read('google_calendar') : Promise.resolve('missing' as const), jOn ? read('jira') : Promise.resolve('missing' as const)])
  const g = gRaw === 'missing' ? undefined : gRaw
  const j = jRaw === 'missing' ? undefined : jRaw
  if (g === undefined && j === undefined) return unavailable('Connected accounts could not be loaded. Ask your administrator to check the database updates and connection.')

  const setupWarning = (gOn && gRaw === 'missing') || (jOn && jRaw === 'missing')

  if (!g && !j) {
    return (
      <section className="card mb" aria-labelledby="sug-h">
        <div className="ch"><h2 id="sug-h"><Icon name="calendar" size={18} /> Suggested entries</h2></div>
        <p className="muted">Save time: connect your {[g === null ? 'Google Calendar' : '', j === null ? 'Jira' : ''].filter(Boolean).join(' and / or ')} once and get suggestions from your meetings and your Jira work. You review every suggestion; nothing is added or submitted automatically. <Link href="/profile">Connect in My Profile</Link></p>
      </section>
    )
  }

  const gActive = g?.connection_status === 'active'
  const jActive = j?.connection_status === 'active' && Boolean(j?.site_id)
  const anyActive = gActive || jActive
  const lastSynced = [g?.last_synced_at, j?.last_synced_at].filter((x): x is string => Boolean(x)).sort().pop() ?? null

  const [rowsRes, ctxRes] = await Promise.all([
    supabase.from('timesheet_suggestions')
      .select('id, provider, source_kind, issue_key, event_title, suggested_project_id, candidate_project_ids, task, description, work_date, start_time, end_time, suggested_duration_minutes, self_response, status, source_change')
      .eq('user_id', profile.id).eq('work_date', date).in('status', ['pending', 'accepted', 'dismissed']).order('start_time', { ascending: true, nullsFirst: false }),
    supabase.rpc('timesheet_day_context', { p_date: date }),
  ])
  const rows = ((rowsRes.data ?? []) as Row[]).filter((r) => (r.provider === 'jira' ? j !== undefined && j !== null : g !== undefined && g !== null))
  if (rowsRes.error || ctxRes.error) return unavailable('Suggestions or the working schedule could not be loaded. Ask your administrator to check database updates 0019 and 0020, then retry.')
  const day = (ctxRes.data ?? null) as DayContext | null
  const pending = rows.filter((r) => r.status === 'pending')
  const accepted = rows.filter((r) => r.status === 'accepted')
  const dismissed = rows.filter((r) => r.status === 'dismissed').length
  const byId = new Map(projects.map((p) => [p.id, p]))
  const label = fmtDate(date, { weekday: 'short', day: 'numeric', month: 'short' })
  const timed = (r: { start_time: string | null; end_time: string | null }): r is { start_time: string; end_time: string } => Boolean(r.start_time && r.end_time)
  const canAdd = canAddSuggestion(editable, sheetStatus)

  const views: SuggestionView[] = pending.map((r) => {
    const w = suggestionWarnings({ ...r, suggested_project_id: r.suggested_project_id && byId.has(r.suggested_project_id) ? r.suggested_project_id : null }, day, entries, pending)
    return {
      id: r.id, title: r.event_title || '(No title)', project: r.suggested_project_id ? byId.get(r.suggested_project_id) ?? null : null,
      candidates: r.candidate_project_ids.map((id) => byId.get(id)).filter((p): p is P => Boolean(p)),
      task: r.task, description: r.description, dateLabel: label,
      start: r.start_time ? hhmm(r.start_time) : null, end: r.end_time ? hhmm(r.end_time) : null, durationMin: r.suggested_duration_minutes,
      source: r.provider, kind: r.source_kind, issueKey: r.issue_key,
      blocked: w.some((x) => x.level === 'block' && x.code !== 'no_project' && x.code !== 'ambiguous_project'),
      warnings: w.map(({ level, text }) => ({ level, text })),
    }
  })
  const othersFor = (id: string) => [...entries, ...pending.filter((p) => p.id !== id && timed(p)).map((p) => ({ start_time: p.start_time as string, end_time: p.end_time as string }))]

  return (
    <section className="card flush mb" aria-labelledby="sug-h">
      <div className="ch">
        <h2 id="sug-h"><Icon name="calendar" size={18} /> Suggested entries</h2>
        {anyActive && (
          <form action={getSuggestions} className="row">
            <input type="hidden" name="date" value={date} />
            <input type="hidden" name="return_path" value={selfPath} />
            <fieldset className="sug-sources" style={{ border: 0, margin: 0, padding: 0 }}>
              <legend className="sr-only">Sources</legend>
              {gActive && <label><input type="checkbox" name="source" value="google_calendar" defaultChecked /> Google Calendar</label>}
              {jActive && <label><input type="checkbox" name="source" value="jira" defaultChecked /> Jira</label>}
              {gActive && <label><input type="checkbox" name="include_busy_without_guests" defaultChecked={rows.some((r) => r.provider === 'google_calendar' && r.description.startsWith(CALENDAR_ATTENDANCE_REVIEW))} /> Include busy events without visible guests</label>}
            </fieldset>
            <SubmitButton className="btn" pendingLabel="Getting suggestions…" disabled={date > today}>Get Suggestions</SubmitButton>
          </form>
        )}
      </div>

      {setupWarning && <div className="sug-foot"><Notice kind="warn">One connected source could not be loaded. <Link href="/profile">Check Connected accounts in My Profile</Link>.</Notice></div>}
      {g && !gActive && <div className="sug-foot"><Notice kind="warn" title="Reconnect Google Calendar">Your Google authorisation is no longer valid. <Link href="/profile">Reconnect in My Profile</Link> to get calendar suggestions again.</Notice></div>}
      {j && j.connection_status !== 'active' && <div className="sug-foot"><Notice kind="warn" title="Reconnect Jira">Your Jira authorisation is no longer valid. <Link href="/profile">Reconnect in My Profile</Link> to get Jira suggestions again.</Notice></div>}
      {j && j.connection_status === 'active' && !j.site_id && <div className="sug-foot"><Notice kind="warn" title="Choose your Jira site"><Link href="/profile">Choose the Jira site in My Profile</Link> before getting Jira suggestions.</Notice></div>}

      {anyActive && (
        <>
          <p className="hint-line sug-foot">
            For {label}: finished meetings from your primary Google Calendar and the worklogs and status changes from your own Jira account, shown for your review. Durations come from the source times, not verified; Jira status changes carry no duration, so you enter the hours. The same hours are never counted twice. Accept adds a draft entry only. You must submit the day separately for approval.
            {lastSynced ? ` Last synced ${fmtStamp(lastSynced, org.timezone)}.` : ''}
          </p>
          {gActive && <p className="hint-line sug-foot">If your work meeting is skipped because Google shows no other guest, select “Include busy events without visible guests” and get suggestions again. This can include solo or personal appointments: accept only work you actually did.</p>}
          {!canAdd && <div className="sug-foot"><Notice kind="info">Suggestions are for review only on this day. You can refresh sources to check for changes, but adding entries requires an editable draft or a day returned for changes.</Notice></div>}
          {views.length === 0 && accepted.length === 0 ? (
            <Empty title="No suggestions yet">{lastSynced ? 'Click Get Suggestions to check your sources again. Dismissed items are not suggested again.' : 'Click Get Suggestions to look for the work you did on this day.'}</Empty>
          ) : (
            <div className="sug-list">
              {views.map((v) => (
                <SuggestionCard key={v.id} s={v} projects={projects} returnPath={selfPath} others={othersFor(v.id)} canAdd={canAdd} />
              ))}
              {accepted.map((r) => (
                <div key={r.id} className="sug-card" aria-label="Accepted suggestion">
                  <div className="sug-top">
                    <div><b>{r.event_title}</b> <span className="muted sm">{r.start_time && r.end_time ? `Original source: ${hhmm(r.start_time)}–${hhmm(r.end_time)} · ${fmtMinutes(toMin(r.end_time) - toMin(r.start_time))}` : 'times confirmed by you'} · {sourceName(r)}</span></div>
                    <span className="badge b-green">Added to your timesheet</span>
                  </div>
                  {r.source_change && (
                    <ul className="sug-warn"><li className="wrn">{sourceChangeText(r.provider, r.source_change)}</li></ul>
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
