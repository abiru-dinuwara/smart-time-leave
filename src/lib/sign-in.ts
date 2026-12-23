import { redirect } from 'next/navigation'
import type { AuthError } from '@supabase/supabase-js'
import { isAppRole, type Profile } from './types'
import type { createClient } from './supabase/server'

const PROFILE_COLS = 'id, email, full_name, emp_no, department, team, position, manager_id, role, tracks_time, active'

const messages = {
  required: 'Enter your email and password.',
  credentials: 'The email or password is incorrect.',
  unconfirmed: 'Confirm your email address before signing in, or contact your administrator.',
  limited: 'Too many sign-in attempts. Wait a few minutes and try again.',
  configuration: 'Sign-in setup is incomplete. Set the Supabase project URL and public API key, then restart the app.',
  unavailable: 'Sign-in is temporarily unavailable. Try again shortly or contact your administrator.',
  profile: 'Your work account has no app profile. Contact your administrator.',
  profile_lookup: 'The app could not load your profile. Ask your administrator to check the database setup.',
  database_setup: 'The app could not load organisation settings. Ask your administrator to check the database connection and migrations.',
  inactive: 'This account has been deactivated. Contact your administrator.',
  role: 'Your account still has a role that is no longer used. Ask the System Administrator to assign one of the current roles.',
  signout: 'Sign-out could not be completed. Try again.',
}

type SignInReason = keyof typeof messages

export function signInMessage(reason: string | undefined) {
  // Only known reason codes get displayed; do not echo arbitrary query-string text.
  return reason && Object.hasOwn(messages, reason) ? messages[reason as SignInReason] : undefined
}

export function loginPath(reason: SignInReason) {
  return `/login?reason=${reason}`
}

export function goToLogin(reason: SignInReason): never {
  redirect(loginPath(reason))
}

export function signInFailure(error: AuthError): SignInReason {
  if (error.code === 'invalid_credentials') return 'credentials'
  if (error.code === 'email_not_confirmed') return 'unconfirmed'
  if (error.code === 'user_banned') return 'inactive'
  if (error.status === 429) return 'limited'
  if (error.status === 401 || error.status === 403) return 'configuration'
  return 'unavailable'
}

export async function readSignInProfile(supabase: Awaited<ReturnType<typeof createClient>>, userId: string) {
  // Check the application profile separately from Supabase Auth so deactivated or incomplete accounts cannot enter.
  const { data, error } = await supabase.from('profiles').select(PROFILE_COLS).eq('id', userId).maybeSingle()
  const profile = data as Profile | null
  if (error) return { reason: 'profile_lookup' } as const
  if (!profile) return { reason: 'profile' } as const
  if (!profile.active) return { reason: 'inactive' } as const
  // Only the eight current roles may sign in (the retired Leadership role grants nothing).
  if (!isAppRole(profile.role)) return { reason: 'role' } as const
  return { profile }
}
