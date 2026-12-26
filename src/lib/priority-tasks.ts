import { hasPersonalWorkflow, type AppRole } from './types'
import type { ApprovalCounts } from './auth'

export const ADD_TIME = '/timesheet?new=1#entry-form'
export const REQUEST_LEAVE = '/leave?new=1#leave-form'
export const REVIEW_DAY = '/timesheet#submission-heading'
export const SUGGESTIONS = '/timesheet?suggestions=1#suggestions'

export type TaskLink = { label: string; href: string }
export type PriorityTask = { title: string; icon: string; description: string; action: TaskLink; secondary?: TaskLink[]; badge?: string }

/** Prefer a queue containing work; never invent a pending count when the server reports an error. */
export function approvalDestination(counts?: ApprovalCounts) {
  if (!counts || counts.error || counts.leave > 0) return '/approvals'
  if (counts.timesheets > 0) return '/approvals?tab=timesheets'
  if (counts.cancellations > 0) return '/approvals?tab=cancellations'
  if (counts.conflicts > 0) return '/approvals?tab=conflicts'
  return '/approvals'
}
export function personalTasks(tracksTime: boolean): PriorityTask[] {
  const leave: PriorityTask = {
    title: 'My leave', icon: 'leave', description: 'Describe when you need time off, or check your balance.',
    action: { label: 'Request leave', href: REQUEST_LEAVE },
    secondary: [{ label: 'Requests & balances', href: '/leave' }],
  }
  return tracksTime ? [{
    title: 'My timesheet', icon: 'clock', description: 'Review suggested work, correct the entries and submit today’s hours.',
    action: { label: 'Review suggestions', href: SUGGESTIONS },
    secondary: [{ label: 'Log time manually', href: ADD_TIME }, { label: 'Review & submit', href: REVIEW_DAY }, { label: 'My week', href: '/timesheet?tab=week' }],
  }, leave] : [leave]
}
const task = (title: string, icon: string, description: string, label: string, href: string, secondary?: TaskLink[]): PriorityTask =>
  ({ title, icon, description, action: { label, href }, secondary })

/** UI priorities only. The existing navigation, route guards and RLS remain authoritative. */
export function priorityTasks(role: AppRole, tracksTime: boolean, counts?: ApprovalCounts): PriorityTask[] {
  const approvals = task('Approvals', 'check', 'Review assigned leave, timesheets and other requests.', 'Review requests', approvalDestination(counts))
  if (counts && !counts.error && counts.total > 0) approvals.badge = `${counts.total} waiting`
  switch (role) {
    case 'employee':
    case 'leader': return personalTasks(tracksTime)
    case 'pm': return [
      task('Projects', 'folder', 'Manage project teams, next-week availability and planned hours.', 'Open projects', '/projects', [{ label: 'New project', href: '/projects?new=1' }]),
      task('Project effort', 'chart', 'Compare planned hours with time logged.', 'Effort report', '/reports'),
    ]
    case 'manager': return [
      approvals,
      task('Team availability', 'users', 'See who is working or on leave.', 'Open team', '/team'),
      task('Capacity', 'trend', 'Check remaining capacity and workload.', 'View capacity', '/capacity', [{ label: 'Reports', href: '/reports' }]),
    ]
    case 'hr': return [
      task('Policies & holidays', 'settings', 'Manage leave rules, holidays and working schedules.', 'Manage policies', '/settings'),
      task('Payroll & reports', 'download', 'Prepare time, leave and payroll exports.', 'Payroll reports', '/reports?report=payroll'),
      task('People', 'idcard', 'Find staff and review employee information.', 'People directory', '/people', [{ label: 'Employee overview', href: '/team' }]),
    ]
    case 'chro': return [
      task('Workforce utilisation', 'chart', 'Review organisation-wide utilisation and available working hours.', 'View utilisation', '/insights'),
      task('HR operations', 'settings', 'Oversee policies, holidays, payroll and people.', 'Policies & holidays', '/settings', [{ label: 'Payroll reports', href: '/reports?report=payroll' }, { label: 'Employee overview', href: '/team' }]),
      {...approvals, secondary: [{label: 'My team capacity',href: '/capacity'}]},
    ]
    case 'ceo': return [
      task('Workforce utilisation', 'chart', 'Review organisation-wide utilisation and available working hours.', 'View utilisation', '/insights'),
      task('Project performance', 'folder', 'Review project summaries and executive reports.', 'Project summaries', '/projects', [{ label: 'Executive reports', href: '/reports' }]),
      approvals,
    ]
    case 'admin': return [
      task('User accounts', 'idcard', 'Create and manage user accounts.', 'Manage accounts', '/people', [{ label: 'Create account', href: '/people?create=1#account-create' }, { label: 'Roles & permissions', href: '/people/roles' }]),
      task('Reporting hierarchy', 'users', 'Assign approvers and resolve routing issues.', 'Manage hierarchy', '/people/hierarchy'),
      task('System administration', 'shield', 'Review activity and configure the system.', 'Audit logs', '/audit', [{ label: 'System settings', href: '/settings' }]),
    ]
  }
}
export const showPersonalShortcuts = (role: AppRole) =>
  hasPersonalWorkflow(role) && role !== 'employee' && role !== 'leader'

/** Preserve the page/date query while adding a presentation-only flag. */
export function withWorkspaceView(path: string, flag: 'new' | 'suggestions', anchor: string) {
  return `${path}${path.includes('?') ? '&' : '?'}${flag}=1#${anchor}`
}
