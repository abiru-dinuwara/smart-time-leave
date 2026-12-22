import Link from 'next/link'
import { Icon } from '@/components/Icon'
import { Field, Notice } from '@/components/ui'
import { fmtMinutes, toMin } from '@/lib/shared/dates'
import type { Meeting } from '@/lib/calendar/ics'
import { addMeetings, removeCalendarLink, saveCalendarLink } from './actions'

type P = { id: string; code: string; name: string }

/**
 * "Meetings from my calendar": read the person's calendar when they ask, tick the meetings
 * that were work, choose the project and add them as normal time entries.
 * The calendar address is never shown back.
 */
export default function MeetingsPanel({
  connected,
  meetings,
  error,
  loadHref,
  projects,
  date,
  dateLabel,
  returnPath,
  existing,
}: {
  connected: boolean
  /** undefined = not loaded yet */
  meetings?: Meeting[]
  error?: string
  loadHref: string
  projects: P[]
  date: string
  dateLabel: string
  returnPath: string
  existing: { start_time: string; end_time: string }[]
}) {
  const hh = (t: string) => t.slice(0, 5)
  const logged = (m: Meeting) => existing.some((e) => hh(e.start_time) === m.start && hh(e.end_time) === m.end)
  const todo = (meetings ?? []).filter((m) => !logged(m))

  return (
    <section className="card mb" aria-labelledby="meetings-heading">
      <div className="ch">
        <h2 id="meetings-heading"><Icon name="calendar" size={18} /> Meetings from my calendar</h2>
        {connected && (
          <span className="row">
            <Link className="btn s" href={loadHref}>{meetings ? 'Reload' : 'Load my meetings'}</Link>
          </span>
        )}
      </div>

      {!connected && (
        <div className="p">
          <p className="muted">Fill your timesheet faster: connect your calendar once, then pick the meetings that were work and add them with one click. Only you can see the calendar address, and you can remove it at any time.</p>
          <details className="form">
            <summary className="btn">Connect my calendar</summary>
            <form action={saveCalendarLink}>
              <input type="hidden" name="return_path" value={returnPath} />
              <Field label="Private calendar address (iCal)" htmlFor="ics-url" required hint="Starts with https:// or webcal://">
                <input id="ics-url" name="ics_url" type="url" inputMode="url" autoComplete="off" required placeholder="https://calendar.google.com/calendar/ical/…/basic.ics" />
              </Field>
              <ul className="muted sm">
                <li><b>Google Calendar:</b> Settings → your calendar → <i>Integrate calendar</i> → <i>Secret address in iCal format</i>.</li>
                <li><b>Outlook:</b> Settings → Calendar → Shared calendars → <i>Publish a calendar</i> → copy the <i>ICS</i> link.</li>
              </ul>
              <Notice kind="info">Treat this address like a password: anyone who has it can read that calendar. It is stored privately for you only, never shown to your manager or anyone else, and used only when you click <b>Load my meetings</b>.</Notice>
              <div className="row form-actions"><button className="btn primary" type="submit">Save and connect</button></div>
            </form>
          </details>
        </div>
      )}

      {connected && error && <div className="p"><Notice kind="bad">{error}</Notice></div>}

      {connected && !error && !meetings && (
        <div className="p"><p className="muted">Click <b>Load my meetings</b> to see the meetings in your calendar on {dateLabel}. Nothing is added until you tick a meeting and confirm.</p></div>
      )}

      {connected && meetings && (
        <div className="p">
          {todo.length === 0 ? (
            <p className="muted">{meetings.length === 0 ? `No meetings found in your calendar on ${dateLabel}.` : 'All meetings in your calendar for this day are already in your timesheet.'}</p>
          ) : projects.length === 0 ? (
            <Notice kind="warn">You are not assigned to any active project, so meetings cannot be added yet.</Notice>
          ) : (
            <form action={addMeetings}>
              <input type="hidden" name="return_path" value={returnPath} />
              <input type="hidden" name="date" value={date} />
              <input type="hidden" name="count" value={todo.length} />
              <p className="muted sm">Tick the meetings that were work, choose the project for each, then add them. You can still edit every entry before you submit the day.</p>
              <div className="table-wrap"><table>
                <thead><tr><th scope="col">Add</th><th scope="col">Meeting</th><th scope="col">Time</th><th scope="col">Project</th></tr></thead>
                <tbody>
                  {todo.map((m, i) => (
                    <tr key={`${m.title}-${m.start}`}>
                      <td>
                        <input type="checkbox" name={`m${i}_on`} defaultChecked aria-label={`Add ${m.title}`} />
                        <input type="hidden" name={`m${i}_title`} value={m.title} />
                        <input type="hidden" name={`m${i}_start`} value={m.start} />
                        <input type="hidden" name={`m${i}_end`} value={m.end} />
                      </td>
                      <td>{m.title}</td>
                      <td className="nowrap">{m.start}–{m.end} <span className="muted sm">({fmtMinutes(toMin(m.end) - toMin(m.start))})</span></td>
                      <td>
                        <select name={`m${i}_project`} defaultValue={projects.length === 1 ? projects[0].id : ''} required aria-label={`Project for ${m.title}`}>
                          <option value="" disabled>Choose…</option>
                          {projects.map((p) => <option key={p.id} value={p.id}>{p.code} — {p.name}</option>)}
                        </select>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table></div>
              <div className="row form-actions"><button className="btn primary" type="submit"><Icon name="plus" size={16} /> Add ticked meetings</button></div>
            </form>
          )}
        </div>
      )}

      {connected && (
        <div className="p">
          <form action={removeCalendarLink} className="inline">
            <input type="hidden" name="return_path" value={returnPath} />
            <button className="btn s ghost" type="submit">Disconnect my calendar</button>
          </form>
        </div>
      )}
    </section>
  )
}
