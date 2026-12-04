'use server'

import { revalidatePath } from 'next/cache'
import { requireAdmin, requireRole } from '@/lib/auth'
import { back, friendly } from '@/lib/flash'
import { hhmmToMin, isIsoDate } from '@/lib/dates'
import { LEAVE_LABEL, type LeaveType } from '@/lib/types'

const text = (f: FormData, k: string) => String(f.get(k) ?? '').trim()

/** Read the chosen ISO weekdays (1=Mon … 7=Sun) from the schedule form. */
function readWorkDays(f: FormData): number[] {
  return [...new Set(f.getAll('work_days').map((v) => Number(v)).filter((n) => Number.isInteger(n) && n >= 1 && n <= 7))].sort((a, b) => a - b)
}

/**
 * Read + validate a working schedule from a form. Mirrors the database check in
 * public.org_settings_before_write() / the employee-schedule constraints (0006).
 * Returns the parsed minutes, or an error message to show the admin.
 */
function readSchedule(f: FormData): { ok: true; days: number[]; dayStart: number; breakStart: number; breakEnd: number; dayEnd: number } | { ok: false; error: string } {
  const days = readWorkDays(f)
  if (days.length === 0) return { ok: false, error: 'Choose at least one working day of the week.' }
  const dayStart = hhmmToMin(text(f, 'day_start'))
  const scheduleMinute = (name: string) => {
    const time = text(f, name)
    return time === '24:00' ? 1440 : hhmmToMin(time)
  }
  const breakStart = scheduleMinute('break_start')
  const breakEnd = scheduleMinute('break_end')
  const dayEnd = scheduleMinute('day_end')
  if ([dayStart, breakStart, breakEnd, dayEnd].some((n) => Number.isNaN(n))) return { ok: false, error: 'Enter valid times (HH:MM) for the working day and break.' }
  if (!(dayStart <= breakStart && breakStart <= breakEnd && breakEnd <= dayEnd && dayEnd > dayStart))
    return { ok: false, error: 'Working hours must read: day start ≤ break start ≤ break end ≤ day end.' }
  if (breakEnd - breakStart >= dayEnd - dayStart) return { ok: false, error: 'The break cannot be as long as the whole working day.' }
  return { ok: true, days, dayStart, breakStart, breakEnd, dayEnd }
}

export async function savePolicies(formData: FormData) {
  const { supabase } = await requireRole('hr', 'chro')
  const policies = (Object.keys(LEAVE_LABEL) as LeaveType[]).map((type) => {
    const raw = text(formData, `days_${type}`)
    const unlimited = formData.get(`unlimited_${type}`) === 'on'
    const days = unlimited ? null : Number(raw)
    if (!unlimited && (raw === '' || days === null || !Number.isFinite(days) || days < 0 || days > 365)) {
      back('/settings', 'error', `Enter an allowance for ${LEAVE_LABEL[type]}, or select Unlimited leave.`)
    }
    const note = text(formData, `note_${type}`)
    if (note.length > 300) back('/settings', 'error', `Keep the ${LEAVE_LABEL[type]} note to 300 characters or fewer.`)
    return { type, days_per_year: days, unlimited, note }
  })
  const { error } = await supabase.rpc('save_leave_policies', { p_policies: policies })
  if (error) back('/settings', 'error', friendly(error.message))
  revalidatePath('/', 'layout')
  back('/settings', 'ok', 'Leave policies saved.')
}

export async function addHoliday(formData: FormData) {
  const { supabase } = await requireRole('hr', 'chro')
  const date = text(formData, 'holiday_date')
  const name = text(formData, 'name')
  if (!isIsoDate(date) || !name || name.length > 120) back('/settings', 'error', 'Enter a valid date and a holiday name of at most 120 characters.')
  const { error } = await supabase.from('holidays').insert({ holiday_date: date, name })
  if (error) back('/settings', 'error', error.message)
  revalidatePath('/', 'layout')
  back('/settings', 'ok', 'Holiday added.')
}

export async function deleteHoliday(formData: FormData) {
  const { supabase } = await requireRole('hr', 'chro')
  const { error } = await supabase.from('holidays').delete().eq('id', text(formData, 'id'))
  if (error) back('/settings', 'error', error.message)
  revalidatePath('/', 'layout')
  back('/settings', 'ok', 'Holiday removed.')
}

/** Technical organisation settings (System Administrator only, update 0010). Audited in the database. */
export async function saveOrg(formData: FormData) {
  const { supabase } = await requireAdmin()
  const orgName = text(formData, 'org_name')
  if (!orgName || orgName.length > 120) back('/settings', 'error', 'Enter a company name of at most 120 characters.')
  const tz = text(formData, 'timezone')
  try {
    new Intl.DateTimeFormat('en', { timeZone: tz })
  } catch {
    back('/settings', 'error', 'That time zone is not valid. Example: Asia/Colombo')
  }
  const hours = Number(text(formData, 'hours_per_day'))
  if (!Number.isFinite(hours) || hours < 1 || hours > 24) back('/settings', 'error', 'Hours per day must be between 1 and 24.')
  const domain = text(formData, 'allowed_email_domain').replace(/^@/, '').toLowerCase()
  if (domain && !/^[a-z0-9.-]+\.[a-z]{2,}$/.test(domain)) back('/settings', 'error', 'Enter a domain such as mycompany.com, or leave it empty.')
  const { data: saved, error } = await supabase
    .from('org_settings')
    .update({ org_name: orgName, hours_per_day: hours, timezone: tz, allowed_email_domain: domain || null })
    .eq('id', true)
    .select('id')
  if (error) back('/settings', 'error', error.message)
  if (!saved?.length) back('/settings', 'error', 'Only an active System Administrator can change these settings.')
  revalidatePath('/', 'layout')
  back('/settings', 'ok', 'Organisation settings saved.')
}

/** Working-schedule defaults, breaks + timesheet back-dating window (System Administrator only, update 0010). */
export async function saveSchedule(formData: FormData) {
  const { supabase } = await requireAdmin()
  const s = readSchedule(formData)
  if (!s.ok) back('/settings', 'error', s.error)
  const rawBackdate = text(formData, 'timesheet_backdate_days')
  const backdate = Number(rawBackdate)
  if (!rawBackdate || !Number.isInteger(backdate) || backdate < 0 || backdate > 30) back('/settings', 'error', 'Back-dating must be a whole number of working days between 0 and 30.')
  const { data: saved, error } = await supabase
    .from('org_settings')
    .update({
      work_days: s.days,
      day_start_min: s.dayStart,
      break_start_min: s.breakStart,
      break_end_min: s.breakEnd,
      day_end_min: s.dayEnd,
      timesheet_backdate_days: backdate,
    })
    .eq('id', true)
    .select('id')
  if (error) back('/settings', 'error', friendly(error.message))
  if (!saved?.length) back('/settings', 'error', 'Only an active System Administrator can change these settings.')
  revalidatePath('/', 'layout')
  back('/settings', 'ok', 'Working schedule saved. New calculations use it straight away.')
}

/** Set (or replace) a per-employee working-schedule override. HR or CHRO only; the database re-checks the role. */
export async function setEmployeeSchedule(formData: FormData) {
  const { supabase } = await requireRole('hr', 'chro')
  const user = text(formData, 'user_id')
  const from = text(formData, 'effective_from')
  if (!user || !isIsoDate(from)) back('/settings', 'error', 'Choose an employee and an effective date.')
  const s = readSchedule(formData)
  if (!s.ok) back('/settings', 'error', s.error)
  const note = text(formData, 'note')
  if (note.length > 300) back('/settings', 'error', 'Keep the schedule note to 300 characters or fewer.')
  const { error } = await supabase.rpc('set_employee_schedule', {
    p_user: user,
    p_effective_from: from,
    p_work_days: s.days,
    p_day_start: s.dayStart,
    p_break_start: s.breakStart,
    p_break_end: s.breakEnd,
    p_day_end: s.dayEnd,
    p_note: note,
  })
  if (error) back('/settings', 'error', friendly(error.message))
  revalidatePath('/', 'layout')
  back('/settings', 'ok', 'Employee schedule override saved.')
}

export async function clearEmployeeSchedule(formData: FormData) {
  const { supabase } = await requireRole('hr', 'chro')
  const { error } = await supabase.rpc('clear_employee_schedule', { p_id: text(formData, 'id') })
  if (error) back('/settings', 'error', friendly(error.message))
  revalidatePath('/', 'layout')
  back('/settings', 'ok', 'Employee schedule override removed.')
}
