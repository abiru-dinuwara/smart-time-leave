import { NextResponse, type NextRequest } from 'next/server'
import { createClient } from '@/lib/supabase/server'
import { getSupabaseConfig } from '@/lib/supabase/config'
import { loginPath } from '@/lib/sign-in'

export async function POST(request: NextRequest) {
  let path = '/login'
  // Sign out this browser session only; other sessions are not deliberately revoked.
  if (getSupabaseConfig()) {
    const supabase = await createClient()
    const { error } = await supabase.auth.signOut({ scope: 'local' })
    if (error) path = loginPath('signout')
  }
  return new NextResponse(null, {
    status: 303,
    headers: { Location: path, 'Cache-Control': 'no-store' },
  })
}
