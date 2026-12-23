import { createServerClient } from '@supabase/ssr'
import { cookies } from 'next/headers'
import { getSupabaseConfig } from './config'

/** Supabase client for server components, server actions and route handlers. */
export async function createClient() {
  const config = getSupabaseConfig()
  if (!config) throw new Error('Supabase URL or public API key is missing or invalid.')
  // Use the request cookie session with the public key so database policies apply to the current user.
  const cookieStore = await cookies()
  return createServerClient(
    config.url,
    config.key,
    {
      cookieOptions: { httpOnly: true },
      cookies: {
        getAll() {
          return cookieStore.getAll()
        },
        setAll(list) {
          try {
            list.forEach(({ name, value, options }) => cookieStore.set(name, value, options))
          } catch {
            // Server Components cannot write cookies. The proxy refreshes them.
          }
        },
      },
    },
  )
}
