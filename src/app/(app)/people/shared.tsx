import type { SupabaseClient } from '@supabase/supabase-js'
import { Tabs } from '@/components/ui'
import type { Profile } from '@/lib/shared/types'
import type { ApproverOption } from './PersonForm'

export const PROFILE_COLS = 'id, email, full_name, emp_no, department, team, position, manager_id, role, tracks_time, active'

export type RoutingIssue = {
  issue: 'no_approver' | 'pending_without_approver'
  profile_id: string
  full_name: string
  request_kind: string | null
  detail: string
}

/** Tabs shared by the three System Administrator user-management pages. */
export function PeopleTabs({ current }: { current: 'people' | 'roles' | 'hierarchy' }) {
  return (
    <Tabs
      current={current}
      items={[
        { key: 'people', label: 'People Management', href: '/people' },
        { key: 'roles', label: 'Roles & Permissions', href: '/people/roles' },
        { key: 'hierarchy', label: 'Reporting Hierarchy', href: '/people/hierarchy' },
      ]}
    />
  )
}

/** Active people who can be assigned as approvers (Managers, CHROs, CEOs). Never an administrator. */
export async function loadApproverOptions(supabase: SupabaseClient): Promise<ApproverOption[]> {
  const { data } = await supabase.from('profiles').select('id, full_name, role').eq('active', true).in('role', ['manager', 'chro', 'ceo']).order('full_name')
  return (data ?? []) as ApproverOption[]
}

export interface AccountImpact {
  reports: number
  /** pending leave + submitted timesheets of the people reporting to this person */
  pending: number
  cancellations: number
  conflicts: number
  /** active projects this person manages as Project Manager */
  projects: number
  /** this person's own unresolved leave / timesheets */
  ownOpen: number
}

/** What changing or deactivating each account would affect (admin only, update 0011: admin_account_impacts). */
export async function loadApproverImpact(supabase: SupabaseClient): Promise<Map<string, AccountImpact>> {
  const { data } = await supabase.rpc('admin_account_impacts')
  return new Map(
    ((data ?? []) as { profile_id: string; direct_reports: number; report_pending_requests: number; report_pending_cancellations: number; report_open_conflicts: number; owned_active_projects: number; own_open_requests: number }[]).map((r) => [
      r.profile_id,
      { reports: r.direct_reports, pending: r.report_pending_requests, cancellations: r.report_pending_cancellations, conflicts: r.report_open_conflicts, projects: r.owned_active_projects, ownOpen: r.own_open_requests },
    ]),
  )
}

/** True when a change to this account needs the administrator's explicit confirmation. */
export const isDisruptive = (i: AccountImpact | undefined) => Boolean(i && (i.reports > 0 || i.projects > 0 || i.ownOpen > 0))

export const byName = (a: Pick<Profile, 'full_name'>, b: Pick<Profile, 'full_name'>) => a.full_name.localeCompare(b.full_name)
