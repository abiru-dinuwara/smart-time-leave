import { headers } from 'next/headers'
import { Icon } from '@/components/Icon'
import { Notice } from '@/components/ui'
import type { AppContext } from '@/lib/auth'
import { rotateCalendarFeed, revokeCalendarFeed } from './actions'

/** "Leave in my calendar": one private link that Google Calendar, Outlook or Apple Calendar can subscribe to. */
export default async function CalendarFeedCard({ ctx }: { ctx: Pick<AppContext, 'supabase' | 'profile'> }) {
  const { data, error } = await ctx.supabase.from('calendar_feeds').select('token').eq('user_id', ctx.profile.id).maybeSingle()
  if (error) return null // update 0017 not applied yet: the card stays hidden
  const token = (data as { token: string } | null)?.token
  let origin = process.env.APP_URL?.trim().replace(/\/+$/, '')
  if (!origin) {
    const h = await headers()
    const host = h.get('x-forwarded-host') ?? h.get('host')
    origin = host ? `${h.get('x-forwarded-proto') ?? 'https'}://${host}` : ''
  }
  const url = token ? `${origin}/feeds/${token}.ics` : ''

  return (
    <section className="card mb" aria-labelledby="feed-heading">
      <div className="ch"><h2 id="feed-heading"><Icon name="calendar" size={18} /> Leave in my calendar</h2></div>
      <div className="p">
        {!token ? (
          <>
            <p className="muted">Show your approved and pending leave, and company holidays, inside Google Calendar, Outlook or Apple Calendar. You paste one private link once; it then stays up to date by itself.</p>
            <form action={rotateCalendarFeed}><button className="btn primary" type="submit">Create my calendar link</button></form>
          </>
        ) : (
          <>
            <label htmlFor="feed-url" className="sm"><b>Your private calendar link</b></label>
            <input id="feed-url" readOnly value={url} style={{ width: '100%' }} aria-describedby="feed-help" />
            <ul className="muted sm" id="feed-help">
              <li><b>Google Calendar:</b> Other calendars <b>+</b> → <i>From URL</i> → paste the link.</li>
              <li><b>Outlook:</b> Add calendar → <i>Subscribe from web</i> → paste the link.</li>
              <li><b>Apple Calendar:</b> File → <i>New Calendar Subscription</i> → paste the link.</li>
            </ul>
            <Notice kind="info">Anyone who has this link can see your leave dates (not the reasons). Calendar apps refresh it every few hours. If it is shared by mistake, create a new link — the old one stops working.</Notice>
            <div className="row form-actions">
              <form action={rotateCalendarFeed} className="inline"><button className="btn s" type="submit">Create a new link</button></form>
              <form action={revokeCalendarFeed} className="inline"><button className="btn s ghost" type="submit">Turn the link off</button></form>
            </div>
          </>
        )}
      </div>
    </section>
  )
}
