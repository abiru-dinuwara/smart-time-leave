// Audit log filter groups, shared by the Audit Logs page and its CSV export.

/** Common action groups for the filter (prefix match on the recorded action). */
export const ACTION_GROUPS: [string, string][] = [
  ['', 'All actions'],
  ['account', 'Accounts & roles'],
  ['reporting', 'Reporting approvers'],
  ['settings', 'System settings'],
  ['leave', 'Leave'],
  ['timesheet', 'Timesheets'],
  ['project', 'Projects'],
]
export const GROUP_FILTER: Record<string, string> = {
  account: 'action.ilike.User account%,action.ilike.Account %,action.ilike.%role assigned,action.eq.Role changed,action.ilike.Role provisioned,action.ilike.System Administrator provisioned,action.ilike.Time tracking changed',
  reporting: 'action.eq.Reporting approver changed,action.ilike.Pending requests%',
  settings: 'action.eq.System settings changed,action.eq.Organisation settings changed,action.ilike.Sign-up domain%',
  leave: 'action.ilike.Leave%',
  timesheet: 'action.ilike.Timesheet%',
  project: 'action.ilike.Project%',
}

