'use server'

import { revalidatePath } from 'next/cache'
import { requireContext } from '@/lib/auth'
import { back } from '@/lib/flash'
import { disconnect } from '@/lib/integrations/google/service'
import { disconnectDeps } from '@/lib/integrations/google/runtime'
import { disconnect as disconnectJiraService } from '@/lib/integrations/jira/service'
import { disconnectDeps as jiraDisconnectDeps } from '@/lib/integrations/jira/runtime'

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

/**
 * Disconnect Jira for the SIGNED-IN person only (the id comes from the session, never from the form).
 * Atlassian documents no endpoint to revoke an OAuth 3LO token, so the stored credentials are deleted here
 * (and never used again) and the person is told where to remove the app at Atlassian. Suggestions that were not
 * accepted are removed; timesheet entries and accepted suggestions are never touched.
 */
export async function disconnectJira() {
  const { user } = await requireContext()
  const d = jiraDisconnectDeps()
  if (!d.ok) back('/profile', 'error', 'Disconnecting needs the server settings for Jira (INTEGRATION_TOKEN_ENCRYPTION_KEY and the server database key). Ask the System Administrator.')
  let r
  try {
    r = await disconnectJiraService((d as Extract<typeof d, { ok: true }>).deps, user.id)
  } catch {
    back('/profile', 'error', 'Jira could not be disconnected just now. Please try again.')
  }
  revalidatePath('/', 'layout')
  if (!r.removed) back('/profile', 'ok', 'Jira was not connected.')
  back('/profile', 'ok', 'Jira disconnected and the stored credentials were deleted. To also remove the app on Atlassian’s side, open id.atlassian.com → Security → Connected apps (or Manage your account → Apps) and remove “Smart Time & Leave”. Your timesheet entries were kept.')
}

/** Choose which Jira site to read, among the sites of the person's OWN connection (checked again by the database). */
export async function chooseJiraSite(formData: FormData) {
  const { supabase } = await requireContext()
  const site = String(formData.get('site_id') ?? '').trim()
  if (!site || site.length > 100) back('/profile', 'error', 'Choose a Jira site.')
  const { data, error } = await supabase.rpc('select_jira_site', { p_site: site })
  if (error) back('/profile', 'error', 'That Jira site cannot be used with your connection.')
  revalidatePath('/', 'layout')
  back('/profile', data ? 'ok' : 'error', data ? 'Jira site saved. Use Get Suggestions on My Timesheet.' : 'Connect Jira first.')
}
