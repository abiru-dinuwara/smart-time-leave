import type { AppContext } from '@/lib/auth'
import { ROUTE_LABEL, roleLabel, routeForRole, type ApprovalRoute } from '@/lib/types'

export interface ApproverInfo {
  /** Approver level for this user's requests; null for the CEO and the System Administrator (no personal requests). */
  route: ApprovalRoute | null
  /** Display label of the approver level ("Manager", "CHRO", "CEO"). */
  level: string
  /** The assigned approver's name, when the assignment is valid. */
  approverName: string | null
  /** True when nobody can approve: submission is blocked (the database refuses it too). */
  blocked: boolean
  /** One sentence for forms: where the request goes. */
  sentence: string
}

/**
 * Who will receive this user's timesheets, leave and cancellation requests: exactly the
 * assigned approver in profiles.manager_id, if that person is active and holds the
 * required role (Employee/Team Leader/PM → Manager; Manager/HR → CHRO; CHRO → CEO).
 * For display only; public._assigned_approver() in the database is the authority.
 */
export async function approverInfo(ctx: Pick<AppContext, 'supabase' | 'profile'>): Promise<ApproverInfo> {
  const route = routeForRole(ctx.profile.role)
  if (!route) {
    return { route: null, level: '', approverName: null, blocked: true, sentence: `The ${roleLabel(ctx.profile.role)} does not submit personal timesheets or leave.` }
  }
  const level = ROUTE_LABEL[route]
  // Reporting assignments are technical account settings: only the System Administrator changes them.
  const who = 'the System Administrator'
  const fix = `Ask ${who} to assign one.`
  if (!ctx.profile.manager_id) {
    return {
      route,
      level,
      approverName: null,
      blocked: true,
      sentence: `You do not have an assigned ${level} yet, so requests cannot be submitted. ${fix}`,
    }
  }
  const { data, error } = await ctx.supabase.from('profiles').select('full_name, active, role').eq('id', ctx.profile.manager_id).maybeSingle()
  if (error) throw new Error('The assigned approver could not be loaded.')
  const m = data as { full_name: string; active: boolean; role: string } | null
  if (!m?.active) {
    return {
      route,
      level,
      approverName: null,
      blocked: true,
      sentence: `Your assigned ${level}’s account is inactive, so requests cannot be submitted. Ask ${who} to assign a new ${level}.`,
    }
  }
  if (m.role !== route) {
    return {
      route,
      level,
      approverName: null,
      blocked: true,
      sentence: `Your requests must be approved by a ${level}, but your assigned approver is not one. Ask ${who} to correct it.`,
    }
  }
  return {
    route,
    level,
    approverName: m.full_name,
    blocked: false,
    sentence: `Your requests are approved by your assigned ${level}, ${m.full_name}.`,
  }
}

