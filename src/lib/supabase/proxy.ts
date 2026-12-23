import { createServerClient } from '@supabase/ssr'
import { NextResponse, type NextRequest } from 'next/server'
import { getSupabaseConfig } from './config'
import { isPublicPath } from './public-paths'

/** Keeps the login session fresh and sends visitors who are not logged in to /login. */
export async function updateSession(request: NextRequest) {
  const path = request.nextUrl.pathname
  // Login, sign-out, the public privacy page, cron jobs and private feeds need no session (see public-paths.ts).
  if (isPublicPath(path)) return NextResponse.next({ request })

  function login(reason?: string) {
    const url = request.nextUrl.clone()
    url.pathname = '/login'
    url.search = ''
    if (reason) url.searchParams.set('reason', reason)
    return NextResponse.redirect(url, { status: 303 })
  }

  const config = getSupabaseConfig()
  if (!config) return login()

  const cookieResponse = new NextResponse()
  const supabase = createServerClient(config.url, config.key, {
    cookieOptions: { httpOnly: true },
    cookies: {
      getAll() {
        return request.cookies.getAll()
      },
      setAll(list, headers) {
        for (const { name, value, options } of list) {
          request.cookies.set(name, value)
          cookieResponse.cookies.set(name, value, options)
        }
        for (const [name, value] of Object.entries(headers)) cookieResponse.headers.set(name, value)
      },
    },
  })

  // Validate the session with Supabase Auth before allowing access to protected routes.
  const { data: { user }, error } = await supabase.auth.getUser()
  const response = user
    ? NextResponse.next({ request })
    : login(error?.status === 429 || (error?.status ?? 0) >= 500 ? 'unavailable' : undefined)

  for (const cookie of cookieResponse.cookies.getAll()) response.cookies.set(cookie)
  for (const [name, value] of cookieResponse.headers) {
    if (name !== 'set-cookie') response.headers.set(name, value)
  }
  return response
}
