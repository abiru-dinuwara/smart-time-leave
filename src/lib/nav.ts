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

/** Task-first navigation, with personal work separate from privileged operations. */
export function navFor(role: AppRole, tracksTime: boolean): NavGroup[] {
  const item = (href: string, label: string, icon: string, badge?: NavItem['badge']): NavItem => ({href,label,icon,...(badge ? {badge} : {})})
  const dashboard = item('/', 'Dashboard', 'dashboard')
  const personal: NavItem[] = hasPersonalWorkflow(role) ? [
    ...(tracksTime ? [item('/timesheet','My Timesheet','clock')] : []),
    item('/leave','My Leave','leave')
  ] : []
  const account = [item('/notifications','Notifications','bell','notifications'),item('/profile','My Profile','idcard')]
  const approval = item('/approvals','Approvals','check','approvals')
  const history = item('/approvals/history','Approval History','history')
  const reports = item('/reports','Reports & Exports','download')
  const projects = item('/projects','Projects','folder')
  const capacity = item('/capacity','Capacity','trend')
  const utilisation = item('/insights','Utilisation','chart')
  const policy = item('/settings','Policies & Holidays','settings')
  const payroll = item('/reports','Payroll & Reports','download')
  const people = item('/people','People Directory','idcard')
  const hr = [policy,payroll,people,item('/team','Employee Overview','users'),history]
  const group = (label: string, items: NavItem[]): NavGroup => ({label,items})
  const myWork = group('My work',personal)
  const myAccount = group('Account',account)
  switch (role) {
    case 'employee':
    case 'leader':
      return [group('My work',[dashboard,...personal]),myAccount]
    case 'pm':
      return [group('Project workspace',[dashboard,projects,reports]),myWork,myAccount]
    case 'manager':
      return [group('Team management',[dashboard,approval,item('/team','Team Availability','users'),capacity,reports]),myWork,myAccount]
    case 'hr':
      return [group('HR operations',[dashboard,...hr]),group('Planning & insights',[projects,capacity,utilisation]),myWork,myAccount]
    case 'chro':
      return [group('HR leadership',[dashboard,utilisation,approval,...hr]),group('Planning & insights',[projects,capacity]),myWork,myAccount]
    case 'ceo':
      return [group('Leadership',[dashboard,utilisation,item('/projects','Project Summaries','folder'),item('/reports','Executive Reports','download')]),group('Assigned approvals',[approval]),myAccount]
    case 'admin':
      return [group('Overview',[dashboard]),group('User management',[item('/people','People Management','idcard'),item('/people/roles','Roles & Permissions','shield'),item('/people/hierarchy','Reporting Hierarchy','users')]),group('System management',[item('/settings','System Settings','settings'),item('/audit','Audit Logs & Export','history')]),group('Account',[...account,{href:'/auth/signout',label:'Sign Out',icon:'lock',action:'signout'}])]
  }
}
