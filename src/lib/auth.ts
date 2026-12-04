import { cache } from 'react'
import { redirect } from 'next/navigation'
import { connection } from 'next/server'
import { createClient } from '@/lib/supabase/server'
import { getSupabaseConfig } from '@/lib/supabase/config'
import { goToLogin, readSignInProfile } from '@/lib/sign-in'
import type { AppRole, OrgSettings } from '@/lib/types'
import { todayIn } from '@/lib/dates'

const ORG_COLS = 'org_name, hours_per_day, timezone, allowed_email_domain, work_days, day_start_min, break_start_min, break_end_min, day_end_min, timesheet_backdate_days'

/**
 * Everything a page needs to know about the logged-in person.
 * Cached per request (React cache), so the layout and the page share one set of queries.
 * Nothing here is cached across requests or users.
 */
export const getContext = cache(async () => {
  // Protected routes must remain request-time pages when built without credentials.
  await connection()
  if (!getSupabaseConfig()) goToLogin('configuration')
  const supabase = await createClient()
  const {
    data: { user },
  } = await supabase.auth.getUser()
  if (!user) return null

  const access = await readSignInProfile(supabase, user.id)
  if (access.reason) goToLogin(access.reason)
  const { profile } = access

  const [settingsRes, reportsRes] = await Promise.all([
    supabase.from('org_settings').select(ORG_COLS).maybeSingle(),
    // head-only count: no rows are transferred
    supabase.from('profiles').select('id', { count: 'exact', head: true }).eq('manager_id', user.id).eq('active', true),
  ])
  if (settingsRes.error || !settingsRes.data || reportsRes.error) goToLogin('database_setup')
  const org = settingsRes.data as OrgSettings
  try {
    new Intl.DateTimeFormat('en', { timeZone: org.timezone })
  } catch {
    org.timezone = 'UTC'
  }
  /** Active people whose line manager is this user. */
  const reports = reportsRes.count ?? 0
  const role = profile.role
  /**
   * Sees the Approvals area: line managers (anyone with direct reports), HR (requests
   * from managers, project managers and leadership), and administrators (legacy
   * requests from people without an active line manager). The database decides
   * what each person may actually approve.
   */
  const isApprover = reports > 0 || role === 'manager' || role === 'hr' || role === 'admin'
  return { supabase, user, profile, org, reports, isApprover, today: todayIn(org.timezone) }
})

export type AppContext = NonNullable<Awaited<ReturnType<typeof getContext>>>

/** Use at the top of every page and server action that needs a logged-in user. */
export async function requireContext() {
  const ctx = await getContext()
  if (!ctx) redirect('/login')
  return ctx
}

/** Same, but only for some roles. Others are sent to the dashboard. */
export async function requireRole(...roles: AppRole[]) {
  const ctx = await requireContext()
  if (!roles.includes(ctx.profile.role)) redirect('/')
  return ctx
}

/** Line managers, HR and administrators. */
export async function requireApprover() {
  const ctx = await requireContext()
  if (!ctx.isApprover) redirect('/')
  return ctx
}

/**
 * What the logged-in user can decide right now (leave + timesheets), using the same
 * routing rules as the approve functions. Cached per request: the layout badge and
 * the dashboard share one database call.
 */
export const getApprovalCounts = cache(async () => {
  const ctx = await getContext()
  if (!ctx || !ctx.isApprover) return { leave: 0, timesheets: 0 }
  const { data } = await ctx.supabase.rpc('approval_counts').maybeSingle()
  const c = data as { leave_pending: number; timesheet_pending: number } | null
  return { leave: c?.leave_pending ?? 0, timesheets: c?.timesheet_pending ?? 0 }
})
