// HR & payroll reporting (update 0023).
//
// One definition per report describes WHO may run it, WHICH database function returns the rows,
// WHICH filters it accepts and HOW each column is shown. The preview on the Reports page, the CSV
// download and the XLSX download all read these definitions, so what you see is what you get.
//
// Every row comes from a SECURITY DEFINER function that checks the role itself, and the query runs
// through the signed-in person's own Supabase session — the database, not this file, decides what
// may be read. The role lists here only produce a clear message early.
import type { Cell } from './csv'
import { hours } from './csv'
import type { AppRole } from '../shared/types'

export type ReportId =
  | 'timesheets' | 'leave' | 'leave_balances' | 'payroll' | 'attendance' | 'project_effort' | 'executive_project_effort'

export type FilterId = 'range' | 'year' | 'status' | 'department' | 'project' | 'employee' | 'leave_type'

export interface Column {
  key: string
  label: string
  /** how the value is turned into a cell: minutes become hours, dates stay ISO text */
  kind?: 'minutes_to_hours' | 'number' | 'text' | 'date' | 'datetime' | 'yesno'
  align?: 'num'
}

export interface ReportDef {
  id: ReportId
  title: string
  description: string
  /** what the reader must understand before using the numbers */
  notes: string[]
  roles: AppRole[]
  rpc: string
  filters: FilterId[]
  /** longest range the database function accepts, in days */
  maxDays: number
  columns: Column[]
}

export const REPORTS: ReportDef[] = [
  {
    id: 'timesheets',
    title: 'Timesheet report',
    description: 'Every timesheet entry in the period, with the project, the hours and who approved the day.',
    notes: [
      'Approved entries only, unless you choose another status.',
      'Hours are the recorded time minus the recorded break.',
    ],
    roles: ['hr', 'chro'],
    rpc: 'timesheet_export',
    filters: ['range', 'status', 'department', 'project', 'employee'],
    maxDays: 400,
    columns: [
      { key: 'work_date', label: 'Date', kind: 'date' },
      { key: 'emp_no', label: 'Employee no.' },
      { key: 'employee_name', label: 'Employee' },
      { key: 'department', label: 'Department' },
      { key: 'team', label: 'Team' },
      { key: 'project_code', label: 'Project' },
      { key: 'project_name', label: 'Project name' },
      { key: 'task', label: 'Task' },
      { key: 'start_time', label: 'Start' },
      { key: 'end_time', label: 'End' },
      { key: 'break_minutes', label: 'Break (min)', kind: 'number', align: 'num' },
      { key: 'worked_minutes', label: 'Hours', kind: 'minutes_to_hours', align: 'num' },
      { key: 'status', label: 'Status' },
      { key: 'approved_by', label: 'Approved by' },
      { key: 'decided_at', label: 'Decided at', kind: 'datetime' },
    ],
  },
  {
    id: 'leave',
    title: 'Approved leave report',
    description: 'One row per approved leave day, with the session and whether that leave type is paid.',
    notes: [
      'Approved leave only. Leave reasons are never included.',
      'Unpaid leave is the only type marked as not paid; the application holds no other pay rules.',
    ],
    roles: ['hr', 'chro'],
    rpc: 'leave_export',
    filters: ['range', 'leave_type', 'department', 'employee'],
    maxDays: 400,
    columns: [
      { key: 'work_date', label: 'Date', kind: 'date' },
      { key: 'emp_no', label: 'Employee no.' },
      { key: 'employee_name', label: 'Employee' },
      { key: 'department', label: 'Department' },
      { key: 'team', label: 'Team' },
      { key: 'leave_type', label: 'Leave type' },
      { key: 'session', label: 'Session' },
      { key: 'leave_hours', label: 'Hours', kind: 'number', align: 'num' },
      { key: 'paid', label: 'Paid', kind: 'yesno' },
      { key: 'request_start', label: 'Request from', kind: 'date' },
      { key: 'request_end', label: 'Request to', kind: 'date' },
      { key: 'approved_by', label: 'Approved by' },
      { key: 'decided_at', label: 'Decided at', kind: 'datetime' },
    ],
  },
  {
    id: 'leave_balances',
    title: 'Leave balance report',
    description: 'Allowance, used, pending and remaining days for every active employee and leave type.',
    notes: ['Balances follow the leave policy of the chosen year.'],
    roles: ['hr', 'chro'],
    rpc: 'leave_balances_export',
    filters: ['year'],
    maxDays: 0,
    columns: [
      { key: 'emp_no', label: 'Employee no.' },
      { key: 'full_name', label: 'Employee' },
      { key: 'department', label: 'Department' },
      { key: 'role', label: 'Role' },
      { key: 'leave_type', label: 'Leave type' },
      { key: 'allocated', label: 'Allowance (days)', kind: 'number', align: 'num' },
      { key: 'used', label: 'Used (days)', kind: 'number', align: 'num' },
      { key: 'pending', label: 'Pending (days)', kind: 'number', align: 'num' },
      { key: 'remaining', label: 'Remaining (days)', kind: 'number', align: 'num' },
    ],
  },
  {
    id: 'payroll',
    title: 'Monthly payroll summary',
    description: 'Per person: scheduled hours, approved worked hours, paid and unpaid leave hours, and planned project hours.',
    notes: [
      'Approved leave is never counted as worked hours.',
      'Hours awaiting approval are listed separately and are not part of worked hours.',
      'The application holds no pay rates, so no amounts are calculated.',
    ],
    roles: ['hr', 'chro'],
    rpc: 'payroll_summary_export',
    filters: ['range', 'department'],
    maxDays: 400,
    columns: [
      { key: 'emp_no', label: 'Employee no.' },
      { key: 'employee_name', label: 'Employee' },
      { key: 'department', label: 'Department' },
      { key: 'team', label: 'Team' },
      { key: 'job_position', label: 'Position' },
      { key: 'period_from', label: 'Period from', kind: 'date' },
      { key: 'period_to', label: 'Period to', kind: 'date' },
      { key: 'scheduled_hours', label: 'Scheduled hours', kind: 'number', align: 'num' },
      { key: 'worked_hours', label: 'Approved worked hours', kind: 'number', align: 'num' },
      { key: 'paid_leave_hours', label: 'Paid leave hours', kind: 'number', align: 'num' },
      { key: 'unpaid_leave_hours', label: 'Unpaid leave hours', kind: 'number', align: 'num' },
      { key: 'leave_days', label: 'Leave days', kind: 'number', align: 'num' },
      { key: 'planned_hours', label: 'Planned project hours', kind: 'number', align: 'num' },
      { key: 'hours_awaiting_approval', label: 'Hours awaiting approval', kind: 'number', align: 'num' },
      { key: 'days_not_submitted', label: 'Working days not submitted', kind: 'number', align: 'num' },
    ],
  },
  {
    id: 'attendance',
    title: 'Attendance report',
    description: 'One row per person per day: scheduled time, approved worked time, leave, and the first and last recorded times.',
    notes: [
      'Built from approved timesheet entries — this application has no clock-in device, so nothing else is implied.',
      'Non-working days and leave days are marked, so an empty day is never mistaken for an absence.',
    ],
    roles: ['hr', 'chro'],
    rpc: 'attendance_export',
    filters: ['range', 'department', 'employee'],
    maxDays: 120,
    columns: [
      { key: 'work_date', label: 'Date', kind: 'date' },
      { key: 'emp_no', label: 'Employee no.' },
      { key: 'employee_name', label: 'Employee' },
      { key: 'department', label: 'Department' },
      { key: 'scheduled_minutes', label: 'Scheduled hours', kind: 'minutes_to_hours', align: 'num' },
      { key: 'worked_minutes', label: 'Worked hours', kind: 'minutes_to_hours', align: 'num' },
      { key: 'leave_minutes', label: 'Leave hours', kind: 'minutes_to_hours', align: 'num' },
      { key: 'first_start', label: 'First start' },
      { key: 'last_end', label: 'Last end' },
      { key: 'entries', label: 'Entries', kind: 'number', align: 'num' },
      { key: 'timesheet_status', label: 'Timesheet' },
      { key: 'note', label: 'Note' },
    ],
  },
  {
    id: 'project_effort',
    title: 'Project effort: planned vs actual',
    description: 'Per project and person in the selected dates: planned hours against approved, awaiting and draft hours, including assigned people with no time logged.',
    notes: [
      'Project Managers see their own projects; HR and the CHRO see every project.',
      'Planned hours here are dated employee allocations, not the lifetime project budget. Earlier hours outside this app are not included.',
      'Only approved hours count as actual effort. Assignment status is current; historical time is retained.',
    ],
    roles: ['pm', 'hr', 'chro'],
    rpc: 'project_effort_detail',
    filters: ['range', 'project'],
    maxDays: 400,
    columns: [
      { key: 'code', label: 'Project' },
      { key: 'project_name', label: 'Project name' },
      { key: 'project_status', label: 'Status' },
      { key: 'pm_name', label: 'Project manager' },
      { key: 'start_date', label: 'Start date', kind: 'date' },
      { key: 'deadline', label: 'Deadline', kind: 'date' },
      { key: 'employee_name', label: 'Employee' },
      { key: 'department', label: 'Department' },
      { key: 'team_status', label: 'Current assignment' },
      { key: 'planned_minutes', label: 'Planned in range (h)', kind: 'minutes_to_hours', align: 'num' },
      { key: 'approved_minutes', label: 'Approved (h)', kind: 'minutes_to_hours', align: 'num' },
      { key: 'pending_minutes', label: 'Awaiting approval (h)', kind: 'minutes_to_hours', align: 'num' },
      { key: 'draft_minutes', label: 'Draft / changes (h)', kind: 'minutes_to_hours', align: 'num' },
      { key: 'variance_minutes', label: 'Approved minus plan (h)', kind: 'minutes_to_hours', align: 'num' },
    ],
  },
  {
    id: 'executive_project_effort',
    title: 'Executive project effort',
    description: 'One row per project: dated plans, approved actual hours, pending and draft effort. No employee-level data.',
    notes: ['Approved hours alone count as actual effort. Variance = approved minus planned for the same dates.', 'Lifetime budget and prior hours are context, not period plans or completion percentages.'],
    roles: ['ceo'],
    rpc: 'executive_project_effort',
    filters: ['range', 'project'],
    maxDays: 400,
    columns: [
      { key: 'code', label: 'Project' },
      { key: 'project_name', label: 'Project name' },
      { key: 'project_status', label: 'Status' },
      { key: 'start_date', label: 'Start date', kind: 'date' },
      { key: 'deadline', label: 'Deadline', kind: 'date' },
      { key: 'budget_hours', label: 'Lifetime budget (h)', kind: 'number', align: 'num' },
      { key: 'prior_hours', label: 'Prior hours (h)', kind: 'number', align: 'num' },
      { key: 'planned_minutes', label: 'Planned in range (h)', kind: 'minutes_to_hours', align: 'num' },
      { key: 'approved_minutes', label: 'Approved (h)', kind: 'minutes_to_hours', align: 'num' },
      { key: 'pending_minutes', label: 'Awaiting approval (h)', kind: 'minutes_to_hours', align: 'num' },
      { key: 'draft_minutes', label: 'Draft / changes (h)', kind: 'minutes_to_hours', align: 'num' },
      { key: 'variance_minutes', label: 'Approved minus plan (h)', kind: 'minutes_to_hours', align: 'num' },
    ],
  },

]

export const reportById = (id: string): ReportDef | undefined => REPORTS.find((r) => r.id === id)

export const reportsFor = (role: AppRole): ReportDef[] => REPORTS.filter((r) => r.roles.includes(role))

export type Row = Record<string, unknown>

/** One value, formatted for a table cell, a CSV cell and a spreadsheet cell alike. */
export function cellValue(col: Column, row: Row): Cell {
  const v = col.key === 'variance_minutes' && row.approved_minutes != null && row.planned_minutes != null ? Number(row.approved_minutes) - Number(row.planned_minutes) : row[col.key]
  if (v === null || v === undefined) return ''
  switch (col.kind) {
    case 'minutes_to_hours': return hours(Number(v))
    case 'number': {
      const n = Number(v)
      return Number.isFinite(n) ? n : ''
    }
    case 'yesno': return Boolean(v)
    case 'datetime': return typeof v === 'string' ? v.replace('T', ' ').slice(0, 19) : String(v)
    default: return String(v)
  }
}

export const reportRows = (def: ReportDef, rows: Row[]): Cell[][] =>
  rows.map((r) => def.columns.map((c) => cellValue(c, r)))

/** A file name a person can recognise a month later: "Payroll summary 2026-12-01 to 2026-12-31.csv". */
export function reportFileName(def: ReportDef, params: { from?: string; to?: string; year?: number }, ext: 'csv' | 'xlsx'): string {
  const part = params.year ? String(params.year) : params.from && params.to ? `${params.from} to ${params.to}` : ''
  return `${def.title}${part ? ` ${part}` : ''}.${ext}`.replace(/[^A-Za-z0-9 ._-]+/g, ' ')
}

/** The arguments the database function expects, built from validated query parameters. */
export function rpcArgs(def: ReportDef, p: {
  from?: string; to?: string; year?: number; status?: string | null; department?: string | null
  project?: string | null; employee?: string | null; leaveType?: string | null
}): Record<string, unknown> {
  const a: Record<string, unknown> = {}
  for (const f of def.filters) {
    switch (f) {
      case 'range': a.p_from = p.from; a.p_to = p.to; break
      case 'year': a.p_year = p.year; break
      case 'status': a.p_status = p.status ?? 'approved'; break
      case 'department': a.p_department = p.department || null; break
      case 'project': a.p_project = p.project || null; break
      case 'employee': a.p_employee = p.employee || null; break
      case 'leave_type': a.p_type = p.leaveType || null; break
    }
  }
  return a
}

export const LEAVE_TYPES = ['annual', 'sick', 'casual', 'unpaid', 'compassionate'] as const
export const TIMESHEET_STATUSES = [
  ['approved', 'Approved only'],
  ['submitted', 'Awaiting approval'],
  ['all', 'Every status'],
] as const
