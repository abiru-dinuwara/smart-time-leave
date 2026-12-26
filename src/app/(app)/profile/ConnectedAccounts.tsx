import { Badge, Card, KV, Notice } from '@/components/ui'
import ConfirmButton from '@/components/ConfirmButton'
import { Icon } from '@/components/Icon'
import { fmtStamp } from '@/lib/dates'
import { googleConfigStatus, GOOGLE_AUTHORIZE_PATH } from '@/lib/integrations/google/config'
import type { AppContext } from '@/lib/auth'
import { jiraConfigStatus, JIRA_AUTHORIZE_PATH } from '@/lib/integrations/jira/config'
import SubmitButton from '@/components/SubmitButton'
import { chooseJiraSite, disconnectGoogleCalendar, disconnectJira, removeFutureLeaveEvents, setLeaveCalendarSync } from './actions'

interface Connection {
  connected_account_email: string
  connection_status: 'active' | 'needs_reconnect'
  status_detail: string | null
  last_synced_at: string | null
  /** update 0022; null when that database update has not been applied yet */
  leave_sync_enabled?: boolean | null
  leave_write_granted?: boolean | null
  last_leave_sync_at?: string | null
}

const DETAIL: Record<string, string> = {
  revoked: 'Access was removed in your Google account, or Google stopped accepting it.',
  expired: 'The authorisation expired.',
  missing_permission: 'The calendar permission was not granted.',
  invalid: 'The stored authorisation could not be used.',
}

interface JiraConnection extends Connection {
  site_id: string | null
  site_name: string | null
  site_url: string | null
  sites: { id: string; name: string; url?: string }[] | null
}

const JIRA_DETAIL: Record<string, string> = {
  revoked: 'Access was removed in your Atlassian account, or Atlassian stopped accepting it.',
  expired: 'The authorisation expired (Atlassian expires an unused connection after 90 days).',
  missing_permission: 'The permission to read Jira work was not granted.',
  invalid: 'The stored authorisation could not be used.',
}

/** Small neutral Jira-style mark (not Atlassian's logo). */
function JiraMark() {
  return (
    <span className="conn-mark" aria-hidden="true">
      <svg width="28" height="28" viewBox="0 0 28 28"><rect x="3" y="3" width="22" height="22" rx="5" fill="#fff" stroke="#0c66e4" strokeWidth="2" /><path d="M9 15l4 4 7-9" fill="none" stroke="#0c66e4" strokeWidth="2.4" strokeLinecap="round" strokeLinejoin="round" /></svg>
    </span>
  )
}

/** Small neutral calendar mark (not Google's logo). */
function CalendarMark() {
  return (
    <span className="conn-mark" aria-hidden="true">
      <svg width="28" height="28" viewBox="0 0 28 28"><rect x="3" y="5" width="22" height="20" rx="3" fill="#fff" stroke="#4285f4" strokeWidth="2" /><rect x="3" y="5" width="22" height="6" rx="3" fill="#4285f4" /><text x="14" y="21" textAnchor="middle" fontSize="9" fontWeight="700" fill="#4285f4">31</text></svg>
    </span>
  )
}

/**
 * "Connected accounts" on My Profile: each person connects their OWN Google Calendar.
 * Nothing secret is ever read here: the page only sees the e-mail, status and last sync time,
 * and only for the signed-in person (row-level security).
 */
export default async function ConnectedAccounts({ ctx }: { ctx: AppContext }) {
  const { supabase, profile, org } = ctx
  const cfg = googleConfigStatus(process.env)
  const { data, error } = await supabase
    .from('calendar_connections')
    .select('connected_account_email, connection_status, status_detail, last_synced_at, leave_sync_enabled, leave_write_granted, last_leave_sync_at')
    .eq('user_id', profile.id)
    .eq('provider', 'google_calendar')
    .maybeSingle()
  let conn = (data as Connection | null) ?? null
  let dbMissing = Boolean(error)
  let leaveSyncAvailable = !error
  if (error) {
    // 0022 not applied yet: fall back to the columns update 0019 created, so the card still works.
    const legacy = await supabase
      .from('calendar_connections')
      .select('connected_account_email, connection_status, status_detail, last_synced_at')
      .eq('user_id', profile.id).eq('provider', 'google_calendar').maybeSingle()
    conn = (legacy.data as Connection | null) ?? null
    dbMissing = Boolean(legacy.error)
    leaveSyncAvailable = false
  }
  const leaveOn = Boolean(conn?.leave_sync_enabled)
  const leaveGranted = Boolean(conn?.leave_write_granted)
  const jcfg = jiraConfigStatus(process.env)
  const { data: jdata, error: jerror } = await supabase
    .from('calendar_connections')
    .select('connected_account_email, connection_status, status_detail, last_synced_at, site_id, site_name, site_url, sites')
    .eq('user_id', profile.id)
    .eq('provider', 'jira')
    .maybeSingle()
  const jconn = (jdata as JiraConnection | null) ?? null
  const jiraDbMissing = Boolean(jerror)
  const jstatus = jconn ? (jconn.connection_status === 'active' ? <Badge label="Connected" tone="green" /> : <Badge label="Reconnect needed" tone="amber" />) : <Badge label="Not connected" tone="gray" />
  const jsites = jconn?.sites ?? []

  const status = conn ? (conn.connection_status === 'active' ? <Badge label="Connected" tone="green" /> : <Badge label="Reconnect needed" tone="amber" />) : <Badge label="Not connected" tone="gray" />

  return (
    <Card className="profile-card conn-card">
      <div className="ch">
        <h2 className="row"><CalendarMark /> Connected accounts</h2>
      </div>
      <section aria-labelledby="gcal-h">
        <div className="row between conn-head">
          <div className="row">
            <Icon name="calendar" size={18} />
            <h3 id="gcal-h">Google Calendar</h3>
            {status}
          </div>
          {!dbMissing && (cfg.ok || conn) && (
            <div className="row">
              {!conn && cfg.ok && (
                <form method="post" action={GOOGLE_AUTHORIZE_PATH}>
                  <button className="btn primary" type="submit">Connect Google Calendar</button>
                </form>
              )}
              {conn && cfg.ok && conn.connection_status !== 'active' && (
                <form method="post" action={GOOGLE_AUTHORIZE_PATH}>
                  {leaveOn && <input type="hidden" name="leave_sync" value="1" />}
                  <button className="btn primary" type="submit">Reconnect Google Calendar</button>
                </form>
              )}
              {conn && (
                <form action={disconnectGoogleCalendar}>
                  <ConfirmButton
                    className="btn danger"
                    confirmClassName="btn danger-solid"
                    title="Disconnect Google Calendar?"
                    message={<p>Access will be revoked at Google and your stored credentials deleted. Suggestions you have not accepted are removed. Timesheet entries you already added are kept.</p>}
                    confirmLabel="Disconnect"
                  >
                    Disconnect
                  </ConfirmButton>
                </form>
              )}
            </div>
          )}
        </div>

        {dbMissing && <Notice kind="warn">This needs a database update (0019) that has not been applied yet. Ask your System Administrator.</Notice>}
        {!dbMissing && !leaveSyncAvailable && <Notice kind="warn">Approved leave sync is unavailable. Ask your System Administrator to check database update 0022.</Notice>}
        {!dbMissing && !cfg.ok && (
          <Notice kind="info" title="Not available yet">
            Google Calendar has not been set up for this application.{' '}
            {profile.role === 'admin'
              ? cfg.missing.length ? `Missing server settings: ${cfg.missing.join(', ')}. See docs/UPDATE-0019-GOOGLE-CALENDAR.md.` : cfg.problem
              : 'Ask your System Administrator. You can keep adding time by hand in the meantime.'}
          </Notice>
        )}
        {conn && conn.connection_status !== 'active' && (
          <Notice kind="warn" title="Your Google authorisation is no longer valid">
            {DETAIL[conn.status_detail ?? ''] ?? DETAIL.invalid} Click <b>Reconnect Google Calendar</b> to sign in with Google again. Nothing you already added to your timesheet is affected.
          </Notice>
        )}

        <KV
          items={[
            ['Status', conn ? (conn.connection_status === 'active' ? 'Connected' : 'Needs reconnection') : 'Not connected'],
            ['Google account', conn ? conn.connected_account_email : '—'],
            ['Last successful sync', conn?.last_synced_at ? fmtStamp(conn.last_synced_at, org.timezone) : conn ? 'Not yet — use Get Suggestions on My Timesheet' : '—'],
            ['Permission', leaveOn && leaveGranted
              ? 'Read-only for suggestions, plus permission to add and remove the leave events this app creates in your own calendar. Nothing else in your calendar is changed.'
              : 'Read-only: events in your primary calendar. Nothing is ever created, changed or deleted in your calendar.'],
            ...(leaveSyncAvailable && conn
              ? [['Approved leave in your calendar', leaveOn && !leaveGranted
                  ? 'Permission required'
                  : leaveOn
                    ? `On — ${conn.last_leave_sync_at ? `last synced ${fmtStamp(conn.last_leave_sync_at, org.timezone)}` : 'nothing synced yet'}`
                    : 'Off'] as [string, string]]
              : []),
          ]}
        />

        {leaveSyncAvailable && conn && (
          <div className="conn-leave">
            <h4>Automatically sync approved leave to Google Calendar</h4>
            <p className="muted sm">
              When this is on, every working day of your <b>approved</b> leave is blocked in your own Google Calendar as a
              private <b>Out of Office</b> event, so colleagues see you as busy. Half-days use your own working hours.
              Nothing is created while a request is still pending or after it is rejected, and if approved leave is
              cancelled the event is removed again. Your leave type and reason are never sent to Google, and nobody is invited.
            </p>
            {conn.connection_status !== 'active' ? (
              <Notice kind="warn">Reconnect Google Calendar first; leave events cannot be added until then.</Notice>
            ) : leaveOn && leaveGranted ? (
              <div className="row">
                <form action={setLeaveCalendarSync}>
                  <input type="hidden" name="enabled" value="0" />
                  <SubmitButton className="btn">Switch off</SubmitButton>
                </form>
                <form action={removeFutureLeaveEvents}>
                  <ConfirmButton
                    className="btn"
                    confirmClassName="btn danger-solid"
                    title="Remove your upcoming leave events?"
                    message={<p>The leave events this app added to your calendar from today onwards are removed. Your approved leave, your balance and your timesheet are not affected.</p>}
                    confirmLabel="Remove them"
                  >
                    Remove my leave events
                  </ConfirmButton>
                </form>
              </div>
            ) : leaveGranted ? (
              <form action={setLeaveCalendarSync}>
                <input type="hidden" name="enabled" value="1" />
                <SubmitButton className="btn primary">Switch on</SubmitButton>
              </form>
            ) : (
              <form method="post" action={GOOGLE_AUTHORIZE_PATH}>
                <input type="hidden" name="leave_sync" value="1" />
                <button className="btn primary" type="submit">Switch on (asks Google for permission)</button>
                <p className="muted sm">Google will ask you once for permission to add events to your own calendar.</p>
              </form>
            )}
          </div>
        )}

        <details className="conn-privacy">
          <summary>What is used, and why</summary>
          <ul className="muted sm">
            <li><b>Used:</b> the title, start and end time of meetings in your primary calendar that have already finished, for the day you choose, and whether you declined them. Only to suggest timesheet entries.</li>
            <li><b>Not used:</b> e-mail, other attendees’ names or addresses, meeting descriptions, locations, links, files, other calendars, or anything outside the calendar. Location, browsing, screenshots and keyboard activity are never collected.</li>
            <li><b>You decide:</b> nothing is added to your timesheet until you accept a suggestion, and nothing is submitted for approval automatically. You can edit or dismiss every suggestion.</li>
            <li><b>Private:</b> your calendar, connection and unaccepted suggestions are private. Assigned approvers and authorised HR can see saved time entries (including drafts) within their permitted scope. Project managers may see saved entries for projects they manage. System administrators do not have business timesheet access.</li>
            <li><b>Your control:</b> you sign in on Google’s own page (this app never sees your Google password). Disconnecting revokes access at Google and deletes the stored credentials.</li>
          </ul>
        </details>
      </section>

      <section aria-labelledby="jira-h" className="conn-section">
        <div className="row between conn-head">
          <div className="row">
            <JiraMark />
            <h3 id="jira-h">Jira</h3>
            {jstatus}
          </div>
          {!jiraDbMissing && (jcfg.ok || jconn) && (
            <div className="row">
              {!jconn && jcfg.ok && (
                <form method="post" action={JIRA_AUTHORIZE_PATH}>
                  <button className="btn primary" type="submit">Connect Jira</button>
                </form>
              )}
              {jconn && jcfg.ok && jconn.connection_status !== 'active' && (
                <form method="post" action={JIRA_AUTHORIZE_PATH}>
                  <button className="btn primary" type="submit">Reconnect Jira</button>
                </form>
              )}
              {jconn && (
                <form action={disconnectJira}>
                  <ConfirmButton
                    className="btn danger"
                    confirmClassName="btn danger-solid"
                    title="Disconnect Jira?"
                    message={<p>Your stored Jira credentials are deleted here. Atlassian offers no way to cancel the grant from this app, so you can also remove “Smart Time &amp; Leave” in your Atlassian account’s connected apps. Jira suggestions you have not accepted are removed. Timesheet entries you already added are kept.</p>}
                    confirmLabel="Disconnect"
                  >
                    Disconnect
                  </ConfirmButton>
                </form>
              )}
            </div>
          )}
        </div>

        {jiraDbMissing && <Notice kind="warn">This needs a database update (0020) that has not been applied yet. Ask your System Administrator.</Notice>}
        {!jiraDbMissing && !jcfg.ok && (
          <Notice kind="info" title="Not available yet">
            Jira has not been set up for this application.{' '}
            {profile.role === 'admin'
              ? jcfg.missing.length ? `Missing server settings: ${jcfg.missing.join(', ')}. See docs/UPDATE-0020-JIRA.md.` : jcfg.problem
              : 'Ask your System Administrator. You can keep adding time by hand in the meantime.'}
          </Notice>
        )}
        {jconn && jconn.connection_status !== 'active' && (
          <Notice kind="warn" title="Your Jira authorisation is no longer valid">
            {JIRA_DETAIL[jconn.status_detail ?? ''] ?? JIRA_DETAIL.invalid} Click <b>Reconnect Jira</b> to sign in with Atlassian again. Nothing you already added to your timesheet is affected.
          </Notice>
        )}
        {jconn && jconn.connection_status === 'active' && !jconn.site_id && jsites.length > 0 && (
          <Notice kind="warn" title="Choose your Jira site">
            Your Atlassian account can use more than one Jira site. Choose the one you log work on.
            <form action={chooseJiraSite} className="row" style={{ marginTop: 8 }}>
              <label className="sr-only" htmlFor="jira-site">Jira site</label>
              <select id="jira-site" name="site_id" defaultValue="" required>
                <option value="" disabled>Choose…</option>
                {jsites.map((x) => <option key={x.id} value={x.id}>{x.name || x.url || x.id}</option>)}
              </select>
              <SubmitButton pendingLabel="Saving…">Use this site</SubmitButton>
            </form>
          </Notice>
        )}
        {jconn && jconn.connection_status === 'active' && jconn.site_id && jsites.length > 1 && (
          <form action={chooseJiraSite} className="row" style={{ margin: '8px 0' }}>
            <label htmlFor="jira-site2" className="muted sm">Switch Jira site</label>
            <select id="jira-site2" name="site_id" defaultValue={jconn.site_id}>
              {jsites.map((x) => <option key={x.id} value={x.id}>{x.name || x.url || x.id}</option>)}
            </select>
            <SubmitButton className="btn" pendingLabel="Saving…">Switch</SubmitButton>
          </form>
        )}

        <KV
          items={[
            ['Status', jconn ? (jconn.connection_status === 'active' ? 'Connected' : 'Needs reconnection') : 'Not connected'],
            ['Atlassian account', jconn ? jconn.connected_account_email : '—'],
            ['Jira site', jconn ? (jconn.site_name || jconn.site_url || (jsites.length ? 'Not chosen yet' : '—')) : '—'],
            ['Last successful sync', jconn?.last_synced_at ? fmtStamp(jconn.last_synced_at, org.timezone) : jconn ? 'Not yet — use Get Suggestions on My Timesheet' : '—'],
            ['Permission', 'Read-only: your Jira worklogs and your own status changes. Nothing is ever created, changed or deleted in Jira.'],
          ]}
        />

        <details className="conn-privacy">
          <summary>What is used, and why</summary>
          <ul className="muted sm">
            <li><b>Used:</b> the worklogs you logged yourself and the status changes you made, for the day you choose: issue key, issue title, project key and the times. Only to suggest timesheet entries.</li>
            <li><b>Not used:</b> comments, descriptions, attachments, other people’s worklogs or changes, or anything else in Jira. Location, browsing, screenshots and keyboard activity are never collected.</li>
            <li><b>No invented hours:</b> a worklog suggests its logged start and duration. A status change has no duration in Jira, so you must enter the hours yourself.</li>
            <li><b>You decide:</b> nothing is added to your timesheet until you accept a suggestion, and nothing is submitted for approval automatically.</li>
            <li><b>Private:</b> your Jira connection and unaccepted suggestions are private. Assigned approvers and authorised HR can see saved time entries (including drafts) within their permitted scope. Project managers may see saved entries for projects they manage. System administrators do not have business timesheet access.</li>
            <li><b>Your control:</b> you sign in on Atlassian’s own page (this app never sees your Atlassian password and no API token is needed). Disconnecting deletes the stored credentials.</li>
          </ul>
        </details>
      </section>
    </Card>
  )
}
