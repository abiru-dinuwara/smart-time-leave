import { NextResponse, type NextRequest } from 'next/server'
import { getContext } from '@/lib/auth'
import { completeConnect, connectFailureText } from '@/lib/integrations/google/service'
import { googleDeps } from '@/lib/integrations/google/runtime'
import { STATE_COOKIE, STATE_COOKIE_PATH } from '@/lib/integrations/google/cookie'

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
    res.headers.set('Cache-Control', 'no-store')
    return res
  }

  const ctx = await getContext()
  if (!ctx) return NextResponse.redirect(new URL('/login', req.nextUrl.origin), 303)
  if (!ctx.personal || !ctx.profile.tracks_time) return done('error', 'Google Calendar suggestions are only available when time tracking is switched on for your account.')

  const d = googleDeps()
  if (!d.ok) return done('error', 'Google Calendar is not configured on this server yet. Ask the System Administrator.')

  const q = req.nextUrl.searchParams
  let result
  try {
    result = await completeConnect(d.deps, {
      userId: ctx.user.id,
      state: q.get('state'),
      cookieState: req.cookies.get(STATE_COOKIE)?.value ?? null,
      code: q.get('code'),
      googleError: q.get('error'),
    })
  } catch {
    return done('error', 'Google Calendar could not be connected. This may need a database update (0019); ask the System Administrator.')
  }
  return result.ok ? done('ok', `Google Calendar connected (${result.email}).`) : done('error', connectFailureText[result.reason])
}
