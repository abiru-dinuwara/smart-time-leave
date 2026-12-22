import { NextResponse, type NextRequest } from 'next/server'
import { getContext } from '@/lib/access/auth'
import { completeConnect, connectFailureText } from '@/lib/integrations/google/service'
import { googleDeps, runLeaveCalendarSync } from '@/lib/integrations/google/runtime'
import { LEAVE_SYNC_COOKIE, STATE_COOKIE, STATE_COOKIE_PATH } from '@/lib/integrations/google/cookie'

export const dynamic = 'force-dynamic'

/**
 * Google sends the browser back here. Nothing in the address (code, state) is logged or shown.
 * The code is only exchanged when: someone is signed in, the state matches this browser's cookie, and the state
 * was created by THAT signed-in person, is unused and not expired. The result is a short message on My Profile.
 */
export async function GET(req: NextRequest) {
  const done = (kind: 'ok' | 'error', message: string) => {
    const res = NextResponse.redirect(new URL(`/profile?${kind}=${encodeURIComponent(message)}`, req.nextUrl.origin), 303)
    res.cookies.set(STATE_COOKIE, '', { httpOnly: true, sameSite: 'lax', path: STATE_COOKIE_PATH, maxAge: 0 })
    res.cookies.set(LEAVE_SYNC_COOKIE, '', { httpOnly: true, sameSite: 'lax', path: STATE_COOKIE_PATH, maxAge: 0 })
    res.headers.set('Cache-Control', 'no-store')
    return res
  }

  const ctx = await getContext()
  if (!ctx) return NextResponse.redirect(new URL('/login', req.nextUrl.origin), 303)
  if (!ctx.personal || !ctx.profile.tracks_time) return done('error', 'Google Calendar suggestions are only available when time tracking is switched on for your account.')

  const d = googleDeps()
  if (!d.ok) return done('error', 'Google Calendar is not configured on this server yet. Ask the System Administrator.')

  const q = req.nextUrl.searchParams
  const wantsLeaveSync = req.cookies.get(LEAVE_SYNC_COOKIE)?.value === '1'
  let result
  try {
    result = await completeConnect(d.deps, {
      userId: ctx.user.id,
      state: q.get('state'),
      cookieState: req.cookies.get(STATE_COOKIE)?.value ?? null,
      code: q.get('code'),
      googleError: q.get('error'),
      wantsLeaveSync,
    })
  } catch {
    return done('error', 'Google Calendar could not be connected. This may need a database update (0019); ask the System Administrator.')
  }
  if (!result.ok) return done('error', connectFailureText[result.reason])
  if (result.leaveSync === 'on') {
    // Start straight away so the first days appear while the employee is still looking at the page.
    const sync = await runLeaveCalendarSync({ userId: ctx.user.id, appUrl: req.nextUrl.origin })
    if (!sync) return done('error', 'Google Calendar connected and leave sync enabled, but the sync worker could not run. Open My Leave to retry or ask your administrator to check the server logs.')
    if (sync.failed || sync.retrying) return done('error', 'Google Calendar connected and leave sync enabled, but some events could not be added. Open My Leave to check the sync status.')
    return done('ok', `Google Calendar connected (${result.email}). Approved leave sync is now enabled.`)
  }
  if (result.leaveSync === 'not_granted') {
    return done('error', `Google Calendar is connected (${result.email}), but permission to add events was not granted, so approved leave cannot be blocked in your calendar. Try again and tick that permission on Google's page.`)
  }
  return done('ok', `Google Calendar connected (${result.email}).`)
}
