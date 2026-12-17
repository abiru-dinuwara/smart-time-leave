import { Badge, Card, KV, Notice } from '@/components/ui'
import ConfirmButton from '@/components/ConfirmButton'
import { Icon } from '@/components/Icon'
import { fmtStamp } from '@/lib/dates'
import { googleConfigStatus, GOOGLE_AUTHORIZE_PATH } from '@/lib/integrations/google/config'
import type { AppContext } from '@/lib/auth'
import { disconnectGoogleCalendar } from './actions'

interface Connection {
  connected_account_email: string
  connection_status: 'active' | 'needs_reconnect'
  status_detail: string | null
  last_synced_at: string | null
}

const DETAIL: Record<string, string> = {
  revoked: 'Access was removed in your Google account, or Google stopped accepting it.',
  expired: 'The authorisation expired.',
  missing_permission: 'The calendar permission was not granted.',
  invalid: 'The stored authorisation could not be used.',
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
    .select('connected_account_email, connection_status, status_detail, last_synced_at')
    .eq('user_id', profile.id)
    .eq('provider', 'google_calendar')
    .maybeSingle()
  const conn = (data as Connection | null) ?? null
  const dbMissing = Boolean(error)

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
          {!dbMissing && cfg.ok && (
            <div className="row">
              {!conn && (
                <form method="post" action={GOOGLE_AUTHORIZE_PATH}>
                  <button className="btn primary" type="submit">Connect Google Calendar</button>
                </form>
              )}
              {conn && conn.connection_status !== 'active' && (
                <form method="post" action={GOOGLE_AUTHORIZE_PATH}>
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
            ['Permission', 'Read-only: events in your primary calendar. Nothing is ever created, changed or deleted in your calendar.'],
          ]}
        />

        <details className="conn-privacy">
          <summary>What is used, and why</summary>
          <ul className="muted sm">
            <li><b>Used:</b> the title, start and end time of meetings in your primary calendar that have already finished, for the day you choose, and whether you declined them. Only to suggest timesheet entries.</li>
            <li><b>Not used:</b> e-mail, other attendees’ names or addresses, meeting descriptions, locations, links, files, other calendars, or anything outside the calendar. Location, browsing, screenshots and keyboard activity are never collected.</li>
            <li><b>You decide:</b> nothing is added to your timesheet until you accept a suggestion, and nothing is submitted for approval automatically. You can edit or dismiss every suggestion.</li>
            <li><b>Private:</b> your managers, HR and administrators cannot see your calendar, your connection or your suggestions. They only see the timesheet entries you submit.</li>
            <li><b>Your control:</b> you sign in on Google’s own page (this app never sees your Google password). Disconnecting revokes access at Google and deletes the stored credentials.</li>
          </ul>
        </details>
      </section>
    </Card>
  )
}
