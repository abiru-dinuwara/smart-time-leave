import { cache } from 'react'
import { redirect } from 'next/navigation'
import { connection } from 'next/server'
import { createClient } from '@/lib/supabase/server'
import { getSupabaseConfig } from '@/lib/supabase/config'
import { goToLogin, readSignInProfile } from '@/lib/access/sign-in'
import { APPROVER_ROLES, hasPersonalWorkflow, rolesApprovedBy, type AppRole, type OrgSettings } from '@/lib/shared/types'
import { todayIn } from '@/lib/shared/dates'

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

  const approvedRoles = rolesApprovedBy(profile.role)
  const [settingsRes, reportsRes] = await Promise.all([
    supabase.from('org_settings').select(ORG_COLS).maybeSingle(),
    // head-only count: no rows are transferred. Only people whose role actually routes to
    // this user's role count (same rule as public._assigned_approver): a stale manager_id
    // left behind by a role change assigns nobody.
    approvedRoles.length
      ? supabase.from('profiles').select('id', { count: 'exact', head: true }).eq('manager_id', user.id).eq('active', true).in('role', approvedRoles)
      : Promise.resolve({ count: 0, error: null }),
  ])
  if (settingsRes.error || !settingsRes.data || reportsRes.error) goToLogin('database_setup')
  const org = settingsRes.data as OrgSettings
  try {
    new Intl.DateTimeFormat('en', { timeZone: org.timezone })
  } catch {
    org.timezone = 'UTC'
  }
  /** Active people validly assigned to this user as their approver (their requests reach this user). */
  const reports = reportsRes.count ?? 0
  const role = profile.role
  /**
   * Sees the Approvals area: the three approver roles (Manager, CHRO, CEO). Each of them
   * can only decide requests from people explicitly assigned to them — the database
   * enforces that; a manager_id pointing at someone of another role grants nothing.
   */
  const isApprover = APPROVER_ROLES.includes(role)
  /** Sees Approval History: approvers (their own decisions/queue) and HR/CHRO (read-only, organisation-wide). */
  const seesApprovalHistory = isApprover || role === 'hr'
  /** Has a personal timesheet and leave (the six business roles; never the CEO or the System Administrator). */
  const personal = hasPersonalWorkflow(role)
  /** Technical administration (accounts, roles, reporting lines, settings, audit log). No business approvals. */
  const isAdmin = role === 'admin'
  return { supabase, user, profile, org, reports, isApprover, seesApprovalHistory, personal, isAdmin, today: todayIn(org.timezone) }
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

/** Managers, CHROs and CEOs (only for requests from people assigned to them). */
export async function requireApprover() {
  const ctx = await requireContext()
  if (!ctx.isApprover) redirect('/')
  return ctx
}

/** Approval History: approvers plus HR (read-only organisation history). */
export async function requireApprovalHistory() {
  const ctx = await requireContext()
  if (!ctx.seesApprovalHistory) redirect('/')
  return ctx
}

/**
 * Pages and actions for one's own timesheet and leave. The CEO and the System Administrator
 * have neither: direct URLs redirect to the dashboard (the database refuses their time
 * entries and leave as well).
 */
export async function requirePersonalWorkflow() {
  const ctx = await requireContext()
  if (!ctx.personal) redirect('/')
  return ctx
}

/**
 * System Administrator pages and actions. Re-checks in the database that the caller is an
 * ACTIVE administrator right now (not just what this request's profile read said).
 * Every mutation is enforced again by RLS and triggers.
 */
export async function requireAdmin() {
  const ctx = await requireRole('admin')
  const { data, error } = await ctx.supabase.rpc('is_active_admin')
  if (error || data !== true) redirect('/')
  return ctx
}

export interface ApprovalCounts {
  leave: number
  timesheets: number
  cancellations: number
  conflicts: number
  total: number
  /** true when the counts could not be loaded (shown as an error, never as "nothing to do") */
  error?: boolean
}

const NO_COUNTS: ApprovalCounts = { leave: 0, timesheets: 0, cancellations: 0, conflicts: 0, total: 0 }

/**
 * What the logged-in user can decide right now, using the same assigned-approver rules
 * as the decide functions. Cached per request: the layout badge and the dashboard share
 * one database call.
 */
export const getApprovalCounts = cache(async (): Promise<ApprovalCounts> => {
  const ctx = await getContext()
  if (!ctx || !ctx.isApprover) return NO_COUNTS
  const { data, error } = await ctx.supabase.rpc('approval_counts').maybeSingle()
  if (error) return { ...NO_COUNTS, error: true }
  const c = data as { leave_pending: number; timesheet_pending: number; cancellation_pending: number; conflict_pending: number } | null
  if (!c) return NO_COUNTS
  const leave = Number(c.leave_pending ?? 0)
  const timesheets = Number(c.timesheet_pending ?? 0)
  const cancellations = Number(c.cancellation_pending ?? 0)
  const conflicts = Number(c.conflict_pending ?? 0)
  return { leave, timesheets, cancellations, conflicts, total: leave + timesheets + cancellations + conflicts }
})
