import { hasPersonalWorkflow, type AppRole } from '@/lib/types'

export interface NavItem {
  href: string
  label: string
  icon: string
  badge?: 'approvals' | 'notifications'
  /** Rendered as a POST form button instead of a link (sign out). */
  action?: 'signout'
}

export interface NavGroup {
  label: string
  items: NavItem[]
}

/**
 * Menu for each of the eight roles (update 0010).
 *  - The six business roles get their own timesheet (if they track time) and leave.
 *  - Approvals only for the approver roles (Manager, CHRO, CEO); HR keeps HR operations
 *    but approves nothing.
 *  - The System Administrator gets technical administration only: no personal timesheet
 *    or leave, no business approvals.
 *  - The CEO keeps executive views and CHRO approvals, and no longer has People
 *    management or the system audit log.
 */
export function navFor(role: AppRole, tracksTime: boolean): NavGroup[] {
  if (role === 'admin') {
    return [
      { label: 'Overview', items: [{ href: '/', label: 'Dashboard', icon: 'dashboard' }] },
      {
        label: 'User Management',
        items: [
          { href: '/people', label: 'People Management', icon: 'idcard' },
          { href: '/people/roles', label: 'Roles & Permissions', icon: 'shield' },
          { href: '/people/hierarchy', label: 'Reporting Hierarchy', icon: 'users' },
        ],
      },
      {
        label: 'System Management',
        items: [
          { href: '/settings', label: 'System Settings', icon: 'settings' },
          { href: '/audit', label: 'Audit Logs', icon: 'history' },
          { href: '/reports', label: 'Reports & Exports', icon: 'download' },
        ],
      },
      {
        label: 'Account',
        items: [
          { href: '/notifications', label: 'Notifications', icon: 'bell', badge: 'notifications' },
          { href: '/profile', label: 'My Profile', icon: 'idcard' },
          { href: '/auth/signout', label: 'Sign Out', icon: 'lock', action: 'signout' },
        ],
      },
    ]
  }

  const personal = hasPersonalWorkflow(role)
  const mine: NavItem[] = [{ href: '/', label: 'Dashboard', icon: 'dashboard' }]
  if (personal && tracksTime) mine.push({ href: '/timesheet', label: 'My Timesheet', icon: 'clock' })
  if (personal) mine.push({ href: '/leave', label: 'My Leave', icon: 'leave' })
  // update 0015: roles that manage people or projects can download team / payroll / project data
  if (role !== 'employee' && role !== 'leader') mine.push({ href: '/reports', label: 'Reports & Exports', icon: 'download' })
  mine.push({ href: '/notifications', label: 'Notifications', icon: 'bell', badge: 'notifications' })
  // STLA-026 (update 0012): every role can open its own read-only profile, as the System Administrator already could
  mine.push({ href: '/profile', label: 'My Profile', icon: 'idcard' })

  const team: NavItem[] = []
  const approver = role === 'manager' || role === 'chro' || role === 'ceo'
  if (approver) team.push({ href: '/approvals', label: 'Approvals', icon: 'check', badge: 'approvals' })
  // update 0015: time + leave of each assigned person for one week, approved together after review
  if (approver) team.push({ href: '/approvals/week', label: 'Team Week', icon: 'calendar' })
  if (approver || role === 'hr') team.push({ href: '/approvals/history', label: 'Approval History', icon: 'history' })
  if (role === 'hr' || role === 'chro' || role === 'ceo') team.push({ href: '/team', label: 'Employee Overview', icon: 'users' })
  else if (role === 'manager') team.push({ href: '/team', label: 'Team Availability', icon: 'users' })
  if (role === 'pm' || role === 'hr' || role === 'chro' || role === 'ceo') team.push({ href: '/projects', label: 'Projects', icon: 'folder' })
  // update 0015: capacity forecast (team, organisation or project scope — see lib/capacity.ts)
  if (approver || role === 'pm' || role === 'hr') team.push({ href: '/capacity', label: 'Capacity', icon: 'trend' })
  // update 0023: leadership utilisation — organisation totals only, for HR, the CHRO and the CEO
  if (role === 'hr' || role === 'chro' || role === 'ceo') team.push({ href: '/insights', label: 'Utilisation', icon: 'chart' })

  const hrAdmin: NavItem[] = []
  // HR and the CHRO: read-only people directory + HR business policies. No account management.
  if (role === 'hr' || role === 'chro') {
    hrAdmin.push({ href: '/people', label: 'People Directory', icon: 'idcard' })
    hrAdmin.push({ href: '/settings', label: 'Policies & Holidays', icon: 'settings' })
  }

  if (role === 'pm') {
    return [
      { label: 'Project workspace', items: [mine[0], ...team, ...mine.filter(i => i.href === '/reports')] },
      { label: 'My work', items: mine.filter(i => i.href === '/timesheet' || i.href === '/leave') },
      { label: 'Account', items: mine.filter(i => i.href === '/notifications' || i.href === '/profile') },
    ]
  }

  const orgWide = role === 'hr' || role === 'chro' || role === 'ceo'
  return [
    { label: 'My work', items: mine },
    ...(team.length ? [{ label: orgWide ? 'Organisation' : 'Team', items: team }] : []),
    ...(hrAdmin.length ? [{ label: 'HR administration', items: hrAdmin }] : []),
  ]
}
