/** The eight active application roles (update 0010: the System Administrator is restored). */
export type AppRole =
  | 'employee'
  | 'leader'
  | 'pm'
  | 'manager'
  | 'hr'
  | 'chro'
  | 'ceo'
  | 'admin'
/** Retired role: still present in old history rows, never assignable, no permissions. */
export type LegacyRole = 'leadership'
/** A role as it may appear in stored history (actor_role etc.). */
export type StoredRole = AppRole | LegacyRole
export const APP_ROLES: readonly AppRole[] = ['employee', 'leader', 'pm', 'manager', 'hr', 'chro', 'ceo', 'admin']
export const isAppRole = (r: unknown): r is AppRole => typeof r === 'string' && (APP_ROLES as readonly string[]).includes(r)
export type LeaveType = 'annual' | 'sick' | 'casual' | 'unpaid' | 'compassionate'
/** Every leave type, in the order used for columns and lists. */
export const LEAVE_TYPES: LeaveType[] = ['annual', 'sick', 'casual', 'unpaid', 'compassionate']
export type LeaveStatus = 'draft' | 'pending' | 'approved' | 'rejected' | 'changes' | 'cancelled'
export type EntryStatus = 'draft' | 'submitted' | 'approved' | 'rejected' | 'changes'
/**
 * Which approver level receives a request (update 0008): the requester's assigned
 * Manager, CHRO or CEO. Always the one person in profiles.manager_id.
 */
export type ApprovalRoute = 'manager' | 'chro' | 'ceo'
/** Route as stored: finished records from before update 0008 may still say 'hr'. */
export type StoredRoute = ApprovalRoute | 'hr'
/** Status as shown in approval lists (timesheet "submitted" is shown as "pending"). */
export type ApprovalStatus = 'pending' | 'approved' | 'rejected' | 'changes' | 'cancelled'
export type Tone = 'gray' | 'blue' | 'green' | 'amber' | 'red'

export interface Profile {
  id: string
  email: string
  full_name: string
  emp_no: string | null
  department: string | null
  team: string | null
  position: string | null
  manager_id: string | null
  role: AppRole
  tracks_time: boolean
  active: boolean
}

export interface OrgSettings {
  org_name: string
  hours_per_day: number
  timezone: string
  allowed_email_domain: string | null
  /** Working-schedule defaults (migration 0006). ISO weekdays 1=Mon … 7=Sun. */
  work_days: number[]
  /** Minutes from midnight. */
  day_start_min: number
  break_start_min: number
  break_end_min: number
  day_end_min: number
  /** How many recent working days a timesheet may be back-dated to. 0 = today only. */
  timesheet_backdate_days: number
}

/** The default org working schedule, used when a column is missing (pre-0006). */
export const DEFAULT_SCHEDULE = {
  work_days: [1, 2, 3, 4, 5],
  day_start_min: 540,
  break_start_min: 780,
  break_end_min: 840,
  day_end_min: 1080,
} as const

/** ISO weekday (1=Mon … 7=Sun) → short label. */
export const WEEKDAY_SHORT: Record<number, string> = { 1: 'Mon', 2: 'Tue', 3: 'Wed', 4: 'Thu', 5: 'Fri', 6: 'Sat', 7: 'Sun' }
export const WEEKDAY_LONG: Record<number, string> = { 1: 'Monday', 2: 'Tuesday', 3: 'Wednesday', 4: 'Thursday', 5: 'Friday', 6: 'Saturday', 7: 'Sunday' }

/** One effective-dated working schedule for a person (public.work_schedule / get_employee_work_schedule, 0006). */
export interface WorkSchedule {
  work_days: number[]
  day_start_min: number
  break_start_min: number
  break_end_min: number
  day_end_min: number
  is_override: boolean
}

/** Row of employee_work_schedules (0006). */
export interface EmployeeSchedule {
  id: string
  user_id: string
  effective_from: string
  work_days: number[]
  day_start_min: number
  break_start_min: number
  break_end_min: number
  day_end_min: number
  note: string
  created_by: string | null
  created_at: string
}

/** System-managed absence minutes for a working day (leave_time_records, 0006). No fake projects. */
export interface LeaveTimeRecord {
  id: string
  leave_request_id: string
  user_id: string
  work_date: string
  leave_type: LeaveType
  leave_session: 'full' | 'AM' | 'PM'
  leave_minutes: number
  status: 'active' | 'revoked'
  historical_estimate: boolean
}

/** A detected clash between logged work and approved leave on the same day (0006). */
export interface TimeLeaveConflict {
  id: string
  user_id: string
  work_date: string
  leave_request_id: string | null
  conflict_type: string
  status: 'open' | 'resolved'
  resolution_type: 'accepted' | 'timesheet_corrected' | 'other' | null
  resolution_note: string | null
  resolved_by: string | null
  resolved_at: string | null
  created_at: string
  updated_at: string
}

/** A request to cancel already-approved leave, routed like the original request (0006). */
export interface LeaveCancellationRequest {
  id: string
  leave_request_id: string
  requested_by: string
  request_reason: string
  status: 'pending' | 'approved' | 'rejected'
  approval_route: StoredRoute | null
  decided_by: string | null
  decided_at: string | null
  decision_note: string | null
  created_at: string
}

/** One row of public.team_availability(date) (0006). */
export interface TeamAvailabilityRow {
  user_id: string
  working_minutes: number
  leave_minutes: number
  available_minutes: number
  full_leave: boolean
  am_leave: boolean
  pm_leave: boolean
  holiday: boolean
  non_working: boolean
  pending_leave: boolean
  open_conflict: boolean
}

/** Shape of public.team_leave_clash(...) jsonb (0006). Minimal info — never leave reasons. */
export interface TeamClash {
  /** distinct PEOPLE (by id, update 0011) */
  affected: number
  /** requests */
  approved: number
  pending: number
  /** distinct people with approved / pending requests (update 0011) */
  approved_people?: number
  pending_people?: number
  members: { name: string; status: 'approved' | 'pending'; start_date: string; end_date: string; half: 'AM' | 'PM' | null }[]
}

export interface Project {
  id: string
  code: string
  name: string
  description: string
  pm_id: string | null
  start_date: string | null
  deadline: string | null
  planned_hours: number
  prior_hours: number
  status: 'active' | 'archived'
}

export interface TimeEntry {
  id: string
  user_id: string
  work_date: string
  week_start: string
  project_id: string
  task: string
  description: string
  start_time: string
  end_time: string
  break_min: number
  status: EntryStatus
  review_note: string | null
  /** Explanation for work outside the project's planned dates (update 0013); absent before 0013. */
  outside_dates_note?: string | null
  submitted_at: string | null
}

/** One daily submission per employee per date (table daily_timesheets, migration 0003). */
export interface DailyTimesheet {
  id: string
  user_id: string
  work_date: string
  status: EntryStatus
  /** First submission time, assigned by the database. Never changes. */
  submitted_at: string | null
  /** Latest (re)submission time. */
  last_submitted_at: string | null
  /** End of the employee's editing window (last_submitted_at + 30 minutes). */
  edit_until: string | null
  resubmissions: number
  reviewed_by: string | null
  reviewed_at: string | null
  review_note: string | null
  approval_route: StoredRoute | null
  created_at: string
}

/** Must match the interval in submit_timesheet_day() (migration 0003). */
export const TIMESHEET_EDIT_WINDOW_MIN = 30

export interface LeaveRequest {
  id: string
  user_id: string
  type: LeaveType
  start_date: string
  end_date: string
  half: 'none' | 'AM' | 'PM'
  days: number
  reason: string
  status: LeaveStatus
  decided_by: string | null
  decided_at: string | null
  decision_note: string | null
  approval_route: StoredRoute | null
  submitted_at: string | null
  last_submitted_at: string | null
  /** End of the requester's editing window for a pending request (last_submitted_at + 30 min), set by the database (0010). */
  edit_until: string | null
  created_at: string
}

/** Must match the interval in leave_before_write() (migration 0010). */
export const LEAVE_EDIT_WINDOW_MIN = 30

export interface LeaveBalanceRow {
  type: LeaveType
  allocated: number | null
  used: number
  pending: number
  remaining: number | null
}

export const ROLE_LABEL: Record<AppRole, string> = {
  employee: 'Employee',
  leader: 'Team Leader',
  pm: 'Project Manager',
  manager: 'Manager',
  hr: 'HR',
  chro: 'CHRO',
  ceo: 'CEO',
  admin: 'System Administrator',
}

/** Long names, for role pickers and the Roles & Permissions page. */
export const ROLE_LONG_LABEL: Record<AppRole, string> = {
  employee: 'Employee',
  leader: 'Team Leader',
  pm: 'Project Manager',
  manager: 'Manager',
  hr: 'Human Resources (HR)',
  chro: 'Chief Human Resources Officer (CHRO)',
  ceo: 'Chief Executive Officer (CEO)',
  admin: 'System Administrator',
}

const LEGACY_ROLE_LABEL: Record<LegacyRole, string> = {
  leadership: 'Leadership (retired role)',
}

/** Label for any stored role, including retired ones in old history. */
export const roleLabel = (r: string | null | undefined): string =>
  !r ? '' : isAppRole(r) ? ROLE_LABEL[r] : (LEGACY_ROLE_LABEL as Record<string, string>)[r] ?? r

export const LEAVE_LABEL: Record<LeaveType, string> = {
  annual: 'Annual leave',
  sick: 'Sick leave',
  casual: 'Casual leave',
  unpaid: 'Unpaid leave',
  compassionate: 'Compassionate leave',
}

export const LEAVE_STATUS_LABEL: Record<LeaveStatus, [string, Tone]> = {
  draft: ['Draft', 'gray'],
  pending: ['Pending approval', 'amber'],
  approved: ['Approved', 'green'],
  rejected: ['Rejected', 'red'],
  changes: ['Changes requested', 'blue'],
  cancelled: ['Cancelled', 'gray'],
}

export const ENTRY_STATUS_LABEL: Record<EntryStatus, [string, Tone]> = {
  draft: ['Draft', 'gray'],
  submitted: ['Pending approval', 'amber'],
  approved: ['Approved', 'green'],
  rejected: ['Rejected', 'red'],
  changes: ['Changes requested', 'blue'],
}

export const APPROVAL_STATUS_LABEL: Record<ApprovalStatus, [string, Tone]> = {
  pending: ['Pending', 'amber'],
  approved: ['Approved', 'green'],
  rejected: ['Rejected', 'red'],
  changes: ['Changes requested', 'blue'],
  cancelled: ['Cancelled', 'gray'],
}

export const ROUTE_LABEL: Record<StoredRoute, string> = {
  manager: 'Manager',
  chro: 'CHRO',
  ceo: 'CEO',
  hr: 'HR (before update 0008)',
}

/**
 * Mirrors public._required_approver_role() (updates 0008 / 0010). Display only — the database decides.
 * Employee / Team Leader / Project Manager → Manager; Manager / HR → CHRO; CHRO → CEO;
 * CEO and System Administrator → null (no personal requests and no approver).
 */
export const routeForRole = (role: StoredRole): ApprovalRoute | null => {
  switch (role) {
    case 'employee':
    case 'leader':
    case 'pm':
      return 'manager'
    case 'manager':
    case 'hr':
      return 'chro'
    case 'chro':
      return 'ceo'
    default:
      return null
  }
}

/** True for the six roles that keep personal timesheets and leave (never the CEO or the System Administrator). */
export const hasPersonalWorkflow = (role: StoredRole): boolean => routeForRole(role) !== null

/** CEO and System Administrator: no timesheet, no leave, no approver (mirrors public._is_exempt_role). */
export const isExemptRole = (role: StoredRole): boolean => !hasPersonalWorkflow(role)

/** Roles that can decide requests (only for people explicitly assigned to them). Never the System Administrator. */
export const APPROVER_ROLES: readonly AppRole[] = ['manager', 'chro', 'ceo']

/**
 * The roles whose requests an approver of `role` decides (the inverse of routeForRole):
 * Manager → Employee, Team Leader, PM; CHRO → Manager, HR; CEO → CHRO; everyone else → none.
 * An assignment in profiles.manager_id only counts when the person's role is in this list
 * (public._assigned_approver applies the same rule), so lists of "people assigned to me"
 * use it to never show someone whose requests cannot reach this approver.
 */
export const rolesApprovedBy = (role: StoredRole): AppRole[] => APP_ROLES.filter((r) => routeForRole(r) === role)

/** "Waiting for Manager approval" etc. */
export const waitingLabel = (route: StoredRoute | null | undefined, approverName?: string | null): string => {
  if (!route) return 'Waiting for approval'
  const level = ROUTE_LABEL[route]
  return approverName ? `Waiting for ${level} approval (${approverName})` : `Waiting for ${level} approval`
}

/** One row of public.approval_records() (migration 0005). */
export interface ApprovalRecord {
  kind: 'leave' | 'timesheet'
  request_id: string
  owner_id: string
  owner_name: string
  owner_department: string | null
  owner_position: string | null
  owner_role: StoredRole
  route: StoredRoute | null
  status: ApprovalStatus
  raw_status: string
  submitted_at: string | null
  last_submitted_at: string | null
  decided_at: string | null
  approver_id: string | null
  approver_name: string | null
  decision_note: string | null
  leave_type: LeaveType | null
  start_date: string | null
  end_date: string | null
  days: number | null
  half: 'none' | 'AM' | 'PM' | null
  reason: string | null
  work_date: string | null
  edit_until: string | null
  resubmissions: number
  total_minutes: number | null
  entry_count: number
  projects: string | null
  can_decide: boolean
  /** The requester's currently assigned approver (update 0008). */
  assigned_approver_id: string | null
  assigned_approver_name: string | null
  total_count: number
}

export interface ProjectMember {
  id: string
  project_id: string
  employee_id: string
  assigned_by: string | null
  assigned_at: string
  unassigned_by: string | null
  unassigned_at: string | null
  active: boolean
}
