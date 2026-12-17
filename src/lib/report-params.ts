// Reading and validating the filters of an HR report (update 0023). Used by the download route and
// by the preview on the Reports page, so both always run exactly the same query.
import { addDays, isIsoDate } from './dates'
import { UUID_RE } from './approval-records'
import { LEAVE_TYPES, TIMESHEET_STATUSES, type ReportDef } from './reports'

export interface ReportParams {
  from?: string
  to?: string
  year?: number
  status?: string | null
  department?: string | null
  project?: string | null
  employee?: string | null
  leaveType?: string | null
}

const one = (sp: URLSearchParams, k: string) => (sp.get(k) ?? '').trim()

/** Defaults: this month so far for a range, the current year for a year. */
export function defaultParams(def: ReportDef, today: string): ReportParams {
  const from = `${today.slice(0, 7)}-01`
  return def.filters.includes('year')
    ? { year: Number(today.slice(0, 4)) }
    : { from, to: today, status: 'approved' }
}

export function readReportParams(def: ReportDef, sp: URLSearchParams, today: string): ReportParams | { error: string } {
  const d = defaultParams(def, today)
  const p: ReportParams = { ...d }

  if (def.filters.includes('range')) {
    const f = one(sp, 'from')
    const t = one(sp, 'to')
    p.from = isIsoDate(f) ? f : d.from
    p.to = isIsoDate(t) ? t : d.to
    if (p.to! < p.from!) return { error: 'The "to" date is before the "from" date.' }
    const days = Math.round((Date.parse(p.to!) - Date.parse(p.from!)) / 86_400_000)
    if (days > def.maxDays) return { error: `Choose a range of at most ${def.maxDays + 1} days for this report.` }
  }
  if (def.filters.includes('year')) {
    const y = Number.parseInt(one(sp, 'year'), 10)
    const now = Number(today.slice(0, 4))
    p.year = Number.isInteger(y) && y >= now - 10 && y <= now + 1 ? y : now
  }
  if (def.filters.includes('status')) {
    const s = one(sp, 'status')
    p.status = (TIMESHEET_STATUSES as readonly (readonly [string, string])[]).some(([k]) => k === s) ? s : 'approved'
  }
  if (def.filters.includes('leave_type')) {
    const t = one(sp, 'leave_type')
    p.leaveType = (LEAVE_TYPES as readonly string[]).includes(t) ? t : null
  }
  if (def.filters.includes('department')) {
    const dep = one(sp, 'department')
    p.department = dep && dep.length <= 100 ? dep : null
  }
  if (def.filters.includes('project')) {
    const pr = one(sp, 'project')
    p.project = UUID_RE.test(pr) ? pr : null
  }
  if (def.filters.includes('employee')) {
    const e = one(sp, 'employee')
    p.employee = UUID_RE.test(e) ? e : null
  }
  return p
}

/** The previous whole month, a handy default for payroll runs. */
export const lastMonth = (today: string) => {
  const to = addDays(`${today.slice(0, 7)}-01`, -1)
  return { from: `${to.slice(0, 7)}-01`, to }
}
