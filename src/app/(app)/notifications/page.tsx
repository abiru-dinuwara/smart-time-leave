import Link from 'next/link'
import { requireContext } from '@/lib/auth'
import { Badge, Empty, Flash, Notice, PageHead, Tabs, one, type SP } from '@/components/ui'
import SubmitButton from '@/components/SubmitButton'
import { fmtDateTime } from '@/lib/dates'
import { markAllRead, markRead } from './actions'

export const metadata = { title: 'Notifications' }

interface N { id: string; text: string; link: string | null; read: boolean; created_at: string }

export default async function NotificationsPage({ searchParams }: { searchParams: SP }) {
  const { supabase, org } = await requireContext()
  const sp = await searchParams
  // Only recent notifications are loaded, so the unread count here is not a lifetime total.
  const { data, error } = await supabase.from('notifications').select('id, text, link, read, created_at').order('created_at', { ascending: false }).limit(100)
  const list = (data ?? []) as N[]
  const unread = list.filter((n) => !n.read).length
  const view = one(sp.view) === 'unread' ? 'unread' : 'all'
  const visible = view === 'unread' ? list.filter(n => !n.read) : list

  return (
    <>
      <PageHead title="Notifications" sub={error ? "Could not load recent notifications" : unread ? `${unread} unread in your latest notifications` : 'No unread notifications in your recent history.'}>
        {unread > 0 && (
          <form action={markAllRead}><SubmitButton className="btn" pendingLabel="Marking…">Mark all as read</SubmitButton></form>
        )}
      </PageHead>
      <Flash ok={one(sp.ok)} error={one(sp.error)} />
      {error && <Notice kind="bad">Notifications could not be loaded. Refresh to try again.</Notice>}
      <Tabs current={view} items={[{key:'all',label:'Recent',href:'/notifications'},{key:'unread',label:'Unread',href:'/notifications?view=unread',count:error ? undefined : unread}]}/>
      <section className="card flush notification-list" aria-label="Recent notifications">
        {error ? <Empty title="Notifications unavailable" icon="bell"/> : visible.length === 0 ? (
          <Empty title={view === 'unread' ? 'No unread notifications here' : 'No notifications yet'} icon="bell">{view === 'unread' ? 'Switch to Recent to see earlier messages.' : 'Approvals, decisions and reminders will show up here.'}</Empty>
        ) : (
          <ul className="list">
            {visible.map((n) => (
              <li className={`li notification-item${n.read ? '' : ' is-unread'}`} key={n.id}>
                {!n.read && <span className="unread-dot" aria-hidden="true" />}
                <div className="grow">
                  <div className={n.read ? 'muted' : 't'}>{n.text}</div>
                  <div className="muted xs">{fmtDateTime(n.created_at, org.timezone)}</div>
                </div>
                <div className="row notification-actions">
                  {!n.read && <Badge label="New" tone="blue" icon={false} />}
                  {n.link && <Link className="btn s" href={n.link}>Open</Link>}
                  {!n.read && (
                    <form action={markRead}><input type="hidden" name="id" value={n.id} /><button className="btn s ghost" type="submit">Mark read</button></form>
                  )}
                </div>
              </li>
            ))}
          </ul>
        )}
      </section>
    </>
  )
}
