import { NextResponse, type NextRequest } from 'next/server'
import { getContext } from '@/lib/access/auth'
import { beginConnect } from '@/lib/integrations/jira/service'
import { jiraDeps } from '@/lib/integrations/jira/runtime'
import { STATE_COOKIE, STATE_COOKIE_PATH } from '@/lib/integrations/jira/cookie'

export const dynamic = 'force-dynamic'

const to = (req: NextRequest, path: string, kind?: 'ok' | 'error', message?: string) => {
  const url = new URL(path, req.nextUrl.origin)
  if (kind && message) url.searchParams.set(kind, message)
  return NextResponse.redirect(url, 303)
}

/**
 * Start "Connect Jira" for the SIGNED-IN person. POST only (a button in My Profile), same-site only.
 * Creates the one-use state, remembers it in an HttpOnly cookie, and sends the browser to Atlassian's own consent
 * page. The employee never types an Atlassian password, API token, client id or secret into this app.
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

  if (!ctx.personal || !ctx.profile.tracks_time) return to(req, '/profile', 'error', 'Jira suggestions are only available when time tracking is switched on for your account.')

  const d = jiraDeps()
  if (!d.ok) return to(req, '/profile', 'error', 'Jira is not configured on this server yet. Ask the System Administrator.')

  let begun
  try {
    begun = await beginConnect(d.deps, ctx.user.id)
  } catch {
    return to(req, '/profile', 'error', 'Jira could not be started. This needs a database update (0020) or a server key; ask the System Administrator.')
  }
  const res = NextResponse.redirect(begun.url, 303)
  res.cookies.set(STATE_COOKIE, begun.state, {
    httpOnly: true, sameSite: 'lax', path: STATE_COOKIE_PATH, maxAge: 600,
    secure: new URL(d.deps.cfg.redirectUri).protocol === 'https:',
  })
  res.headers.set('Cache-Control', 'no-store')
  return res
}
