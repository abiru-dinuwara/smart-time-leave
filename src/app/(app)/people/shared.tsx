import type { SupabaseClient } from '@supabase/supabase-js'
import { Tabs } from '@/components/ui'
import type { Profile } from '@/lib/types'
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

/** Reports + waiting requests per approver (admin only). */
export async function loadApproverImpact(supabase: SupabaseClient) {
  const { data } = await supabase.rpc('admin_approver_impact')
  return new Map(((data ?? []) as { approver_id: string; reports: number; pending_requests: number }[]).map((r) => [r.approver_id, { reports: r.reports, pending: r.pending_requests }]))
}

export const byName = (a: Pick<Profile, 'full_name'>, b: Pick<Profile, 'full_name'>) => a.full_name.localeCompare(b.full_name)
