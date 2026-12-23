import { APPROVER_ROLES, type AppRole } from './types'

/** Business workspaces; data-level checks remain in SQL migration 0028. */
export const HR_ROLES: AppRole[] = ['hr', 'chro']
export const PROJECT_DETAIL_ROLES: AppRole[] = ['pm', ...HR_ROLES]
export const PROJECT_SUMMARY_ROLES: AppRole[] = [...PROJECT_DETAIL_ROLES, 'ceo']
export const UTILISATION_ROLES: AppRole[] = [...HR_ROLES, 'ceo']
export const TEAM_OVERVIEW_ROLES: AppRole[] = ['manager', ...HR_ROLES]
export const REPORT_WORKSPACE_ROLES: AppRole[] = ['pm', 'manager', ...HR_ROLES, 'ceo']
export const APPROVAL_WORKSPACE_ROLES = APPROVER_ROLES
// Keep these page scopes aligned with the server and database permission checks when adding roles.
export const CAPACITY_SCOPES: Record<AppRole, ('team' | 'org' | 'project')[]> = {
  employee: [], leader: [], pm: [], manager: ['team'], hr: ['org', 'project'],
  chro: ['team', 'org', 'project'], ceo: [], admin: [],
}
