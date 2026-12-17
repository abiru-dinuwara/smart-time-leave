'use server'

import { revalidatePath } from 'next/cache'
import { requireContext } from '@/lib/auth'
import { back } from '@/lib/flash'
import { disconnect } from '@/lib/integrations/google/service'
import { disconnectDeps } from '@/lib/integrations/google/runtime'

/**
 * Disconnect Google Calendar for the SIGNED-IN person only (the id comes from the session, never from the form).
 * Revokes the grant at Google when possible, then deletes the stored credentials and the suggestions that were
 * not accepted. Timesheet entries are never touched.
 */
export async function disconnectGoogleCalendar() {
  const { user } = await requireContext()
  const d = disconnectDeps()
  if (!d.ok) back('/profile', 'error', 'Disconnecting needs the server settings for Google Calendar (INTEGRATION_TOKEN_ENCRYPTION_KEY and the server database key). Ask the System Administrator.')
  let r
  try {
    r = await disconnect((d as Extract<typeof d, { ok: true }>).deps, user.id)
  } catch {
    back('/profile', 'error', 'Google Calendar could not be disconnected just now. Please try again.')
  }
  revalidatePath('/', 'layout')
  if (!r.removed) back('/profile', 'ok', 'Google Calendar was not connected.')
  back('/profile', 'ok', r.revokedAtGoogle
    ? 'Google Calendar disconnected. Access was revoked at Google and the stored credentials were deleted. Your timesheet entries were kept.'
    : 'Google Calendar disconnected and the stored credentials were deleted. Google could not confirm the revocation, so also remove “Smart Time & Leave” at myaccount.google.com/permissions. Your timesheet entries were kept.')
}
