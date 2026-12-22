// Reading and validating the filters of an HR report (update 0023). Used by the download route and
// by the preview on the Reports page, so both always run exactly the same query.
import { addDays, isIsoDate } from '../shared/dates'
import { UUID_RE } from './approval-records'
import { LEAVE_TYPES, TIMESHEET_STATUSES, type FilterId, type ReportDef } from './reports'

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
const FILTER_KEYS: Record<FilterId, readonly string[]> = {
  range: ['from', 'to'], year: ['year'], status: ['status'],
  department: ['department'], project: ['project'], employee: ['employee'], leave_type: ['leave_type'],
}

/** Defaults: this month so far for a range, the current year for a year. */
export function defaultParams(def: ReportDef, today: string): ReportParams {
  const from = `${today.slice(0, 7)}-01`
  return def.filters.includes('year')
    ? { year: Number(today.slice(0, 4)) }
    : { from, to: today, status: 'approved' }
}

export function readReportParams(def: ReportDef, sp: URLSearchParams, today: string): ReportParams | { error: string } {
  // A missing or explicitly empty filter means the documented default / all.
  // Reject malformed nonempty values and repeated keys instead of silently widening a report.
  for (const key of def.filters.flatMap((f) => FILTER_KEYS[f])) {
    const values = sp.getAll(key)
    if (values.length > 1) return { error: `Choose only one value for "${key}".` }
    if (values[0] && !values[0].trim()) return { error: `The "${key}" filter is invalid. Clear it or choose a valid value.` }
  }
  const d = defaultParams(def, today)
  const p: ReportParams = { ...d }

  if (def.filters.includes('range')) {
    const f = one(sp, 'from')
    const t = one(sp, 'to')
    if (f && !isIsoDate(f)) return { error: 'Enter a valid "from" date (YYYY-MM-DD).' }
    if (t && !isIsoDate(t)) return { error: 'Enter a valid "to" date (YYYY-MM-DD).' }
    p.from = f || d.from
    p.to = t || d.to
    if (p.to! < p.from!) return { error: 'The "to" date is before the "from" date.' }
    const days = Math.round((Date.parse(p.to!) - Date.parse(p.from!)) / 86_400_000)
    if (days > def.maxDays) return { error: `Choose a range of at most ${def.maxDays + 1} days for this report.` }
  }
  if (def.filters.includes('year')) {
    const raw = one(sp, 'year')
    const now = Number(today.slice(0, 4))
    const y = raw ? Number(raw) : now
    if (raw && (!/^\d{4}$/.test(raw) || !Number.isInteger(y) || y < now - 10 || y > now + 1)) {
      return { error: `Choose a year between ${now - 10} and ${now + 1}.` }
    }
    p.year = y
  }
  if (def.filters.includes('status')) {
    const s = one(sp, 'status')
    if (s && !TIMESHEET_STATUSES.some(([k]) => k === s)) return { error: 'Choose a valid timesheet status.' }
    p.status = s || 'approved'
  }
  if (def.filters.includes('leave_type')) {
    const t = one(sp, 'leave_type')
    if (t && !(LEAVE_TYPES as readonly string[]).includes(t)) return { error: 'Choose a valid leave type.' }
    p.leaveType = t || null
  }
  if (def.filters.includes('department')) {
    const dep = one(sp, 'department')
    if (dep.length > 100) return { error: 'The department filter must be 100 characters or fewer.' }
    p.department = dep || null
  }
  if (def.filters.includes('project')) {
    const pr = one(sp, 'project')
    if (pr && !UUID_RE.test(pr)) return { error: 'Choose a valid project.' }
    p.project = pr || null
  }
  if (def.filters.includes('employee')) {
    const e = one(sp, 'employee')
    if (e && !UUID_RE.test(e)) return { error: 'Choose a valid employee.' }
    p.employee = e || null
  }
  return p
}

/** The previous whole month, a handy default for payroll runs. */
export const lastMonth = (today: string) => {
  const to = addDays(`${today.slice(0, 7)}-01`, -1)
  return { from: `${to.slice(0, 7)}-01`, to }
}
