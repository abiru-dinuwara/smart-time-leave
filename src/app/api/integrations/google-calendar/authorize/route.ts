import { NextResponse, type NextRequest } from 'next/server'
import { getContext } from '@/lib/access/auth'
import { beginConnect } from '@/lib/integrations/google/service'
import { googleDeps } from '@/lib/integrations/google/runtime'
import { LEAVE_SYNC_COOKIE, STATE_COOKIE, STATE_COOKIE_PATH } from '@/lib/integrations/google/cookie'

export const dynamic = 'force-dynamic'

const to = (req: NextRequest, path: string, kind?: 'ok' | 'error', message?: string) => {
  const url = new URL(path, req.nextUrl.origin)
  if (kind && message) url.searchParams.set(kind, message)
  return NextResponse.redirect(url, 303)
}

/**
 * Start "Connect Google Calendar" for the SIGNED-IN person. POST only (a button in My Profile), same-site only.
 * Creates the one-use state and PKCE verifier, remembers the state in an HttpOnly cookie, and sends the browser
 * to Google's own consent page. The employee never types a Google password, client id or secret into this app.
 */
export async function POST(req: NextRequest) {
  const ctx = await getContext()
  if (!ctx) return to(req, '/login')

  // Same-site check: the request must come from this site's own page.
  const origin = req.headers.get('origin')
  const host = req.headers.get('x-forwarded-host') ?? req.headers.get('host')
  let originHost: string | null = null
  try { originHost = origin ? new URL(origin).host : null } catch { /* malformed */ }
  if (!originHost || originHost !== host) return new NextResponse('Forbidden', { status: 403 })

  if (!ctx.personal || !ctx.profile.tracks_time) return to(req, '/profile', 'error', 'Google Calendar suggestions are only available when time tracking is switched on for your account.')

  const d = googleDeps()
  if (!d.ok) return to(req, '/profile', 'error', 'Google Calendar is not configured on this server yet. Ask the System Administrator.')

  // "Switch on approved-leave sync" asks Google for the extra write permission as well.
  let wantsLeaveSync = false
  try {
    const form = await req.formData()
    wantsLeaveSync = String(form.get('leave_sync') ?? '') === '1'
  } catch { /* no form body: a plain connect */ }

  let begun
  try {
    begun = await beginConnect(d.deps, ctx.user.id, wantsLeaveSync)
  } catch {
    return to(req, '/profile', 'error', 'Google Calendar could not be started. This needs a database update (0019) or a server key; ask the System Administrator.')
  }
  const res = NextResponse.redirect(begun.url, 303)
  res.cookies.set(STATE_COOKIE, begun.state, {
    httpOnly: true, sameSite: 'lax', path: STATE_COOKIE_PATH, maxAge: 600,
    secure: new URL(d.deps.cfg.redirectUri).protocol === 'https:',
  })
  res.cookies.set(LEAVE_SYNC_COOKIE, wantsLeaveSync ? '1' : '', {
    httpOnly: true, sameSite: 'lax', path: STATE_COOKIE_PATH, maxAge: wantsLeaveSync ? 600 : 0,
    secure: new URL(d.deps.cfg.redirectUri).protocol === 'https:',
  })
  res.headers.set('Cache-Control', 'no-store')
  return res
}
