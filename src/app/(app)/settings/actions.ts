'use server'

import { nudgeQueuedPlans } from '@/lib/projects/project-replan-nudge'
import { revalidatePath } from 'next/cache'
import { requireAdmin, requireRole } from '@/lib/access/auth'
import { back, friendly, isMissingFunction } from '@/lib/shared/flash'
import { hhmmToMin, isIsoDate } from '@/lib/shared/dates'
import { LEAVE_LABEL, type LeaveType } from '@/lib/shared/types'
import { UUID_RE } from '@/lib/reports/approval-records'
import { reminderSchedule } from '@/lib/reminders/schedule'

const text = (f: FormData, k: string) => String(f.get(k) ?? '').trim()
const NOTE_MAX = 300
const NAME_MAX = 120
/** Same rule as public._require_correction_reason() in the database (update 0012). */
const REASON_MIN = 10

/**
 * A change dated before today rewrites history (BUG-002, update 0012): it needs
 * the explicit "historical correction" acknowledgement AND a meaningful reason.
 * The database enforces the same rule; this only gives a clear message first.
 */
function correctionReason(f: FormData, field: string, what: string): string {
  const reason = text(f, field)
  if (reason.length < REASON_MIN) {
    back('/settings', 'error', `${what} is a historical correction, so it needs a reason of at least ${REASON_MIN} characters explaining what was wrong (${reason.length} entered). Nothing was saved.`)
  }
  if (reason.length > NOTE_MAX) back('/settings', 'error', `The reason must be ${NOTE_MAX} characters or fewer (${reason.length} entered). Nothing was saved.`)
  return reason
}

/** Optional note: never shortened — too long is an error the person can fix (update 0011). */
function note(f: FormData, k: string, path = '/settings') {
  const v = text(f, k)
  if (v.length > NOTE_MAX) back(path, 'error', `The note must be ${NOTE_MAX} characters or fewer (${v.length} entered). Nothing was saved.`)
  return v
}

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

/**
 * Leave allowances (HR / CHRO). Every type needs an explicit choice (BUG-FM-01):
 * a number of days, or the "No annual limit" box. A blank box is an error, never
 * "unlimited". Reductions that leave people over their allowance need an explicit
 * acknowledgement; approved leave is never changed (BUG-ST-07, POL-09).
 */
export async function savePolicies(formData: FormData) {
  const { supabase } = await requireRole('hr', 'chro')
  const policies: { type: LeaveType; days_per_year: number | null; note: string }[] = []
  for (const type of Object.keys(LEAVE_LABEL) as LeaveType[]) {
    const unlimited = formData.get(`unlimited_${type}`) === 'on'
    const raw = text(formData, `days_${type}`)
    let days: number | null = null
    if (unlimited) {
      if (raw !== '') back('/settings', 'error', `${LEAVE_LABEL[type]}: either enter a number of days or tick "No annual limit" — not both. Nothing was saved.`)
    } else {
      if (raw === '') back('/settings', 'error', `${LEAVE_LABEL[type]}: enter the allowance in days, or tick "No annual limit". Nothing was saved.`)
      days = Number(raw)
      if (!Number.isFinite(days) || days < 0 || days > 365 || days * 2 !== Math.trunc(days * 2)) {
        back('/settings', 'error', `${LEAVE_LABEL[type]}: enter 0–365 days in whole or half days. Nothing was saved.`)
      }
    }
    policies.push({ type, days_per_year: days, note: note(formData, `note_${type}`) })
  }
  if (formData.get('ack_impact') !== 'on') {
    const { data: impact, error: impErr } = await supabase.rpc('leave_policy_impact', { p_policies: policies })
    if (impErr) back('/settings', 'error', `The effect of this change could not be checked: ${friendly(impErr.message)} Nothing was saved.`)
    const rows = (impact ?? []) as { type: LeaveType; year: number; proposed: number; employees_over: number; max_committed: number }[]
    if (rows.length) {
      back('/settings', 'error', `Nothing was saved. With these allowances ${rows.map((r) => `${r.employees_over} person(s) would already be over their ${LEAVE_LABEL[r.type]} allowance in ${r.year} (up to ${r.max_committed} days approved or pending)`).join('; ')}. Their approved leave would not change, but new requests would be refused. Tick "I understand" and save again to apply it.`)
    }
  }
  // Update 0013 (BUG-004 / STLA-084): the database refuses a reduction below approved + pending
  // leave unless it is confirmed, and records the confirmed one as an authorised exception.
  const ack = formData.get('ack_impact') === 'on'
  let { error } = await supabase.rpc('save_leave_policies', { p_policies: policies, p_ack_impact: ack })
  if (error && isMissingFunction(error.message)) {
    // database without 0013 yet: the earlier save (the warning above still applies)
    ;({ error } = await supabase.rpc('save_leave_policies', { p_policies: policies }))
  }
  if (error) {
    const msg = error.message.replace(/^.*ALLOWANCE_BELOW_COMMITTED:\s*/, '')
    back('/settings', 'error', msg === error.message ? error.message : `${msg} Tick "I understand" and save again.`)
  }
  revalidatePath('/', 'layout')
  back('/settings', 'ok', ack ? 'Leave policies saved. The authorised exception is recorded in the audit log.' : 'Leave policies saved.')
}

export async function addHoliday(formData: FormData) {
  const { supabase, today } = await requireRole('hr', 'chro')
  const date = text(formData, 'holiday_date')
  const name = text(formData, 'name')
  if (!isIsoDate(date) || !name) back('/settings', 'error', 'Enter a date and a name.')
  if (name.length > NAME_MAX) back('/settings', 'error', `The holiday name must be ${NAME_MAX} characters or fewer (${name.length} entered). Nothing was saved.`)
  // BUG-002 (update 0012): a holiday on a past date changes the working days already used
  const historical = date < today
  let reason = ''
  if (historical) {
    if (formData.get('ack_history') !== 'on') {
      back('/settings', 'error', `Nothing was saved. ${date} is in the past, so adding it is a historical correction. Tick "This is a historical correction" and give a reason.`)
    }
    reason = correctionReason(formData, 'reason', `Adding a holiday on ${date}`)
  }
  // BUG-ST-06: show what the holiday touches before it is added
  if (formData.get('ack_impact') !== 'on') {
    const { data: impact, error: impErr } = await supabase.rpc('holiday_change_impact', { p_dates: [date] })
    if (impErr) back('/settings', 'error', `The effect of this holiday could not be checked: ${friendly(impErr.message)} Nothing was saved.`)
    const i = ((impact ?? []) as { approved_leave: number; pending_leave: number; approved_timesheets: number; logged_entries: number }[])[0]
    if (i && i.approved_leave + i.pending_leave + i.approved_timesheets + i.logged_entries > 0) {
      back('/settings', 'error', `Nothing was saved. ${date} already has ${i.approved_leave} approved and ${i.pending_leave} pending leave request(s), ${i.approved_timesheets} approved timesheet(s) and ${i.logged_entries} logged time entr(ies). Approved leave keeps its recorded days; pending requests will need changes before they can be approved. Tick "I understand" and add it again to continue.`)
    }
  }
  const { error } = await supabase.rpc('add_holiday', { p_date: date, p_name: name, p_reason: reason, p_ack_historical: historical })
  if (error) back('/settings', 'error', friendly(error.message))
  nudgeQueuedPlans()
  revalidatePath('/', 'layout')
  back('/settings', 'ok', historical ? `Holiday added as a historical correction for ${date}. The reason is recorded in the audit log.` : 'Holiday added.')
}

export async function deleteHoliday(formData: FormData) {
  const { supabase, today } = await requireRole('hr', 'chro')
  const id = text(formData, 'id')
  const date = text(formData, 'holiday_date')
  if (!UUID_RE.test(id)) back('/settings', 'error', 'That holiday was not found. Nothing was changed.')
  // the database re-reads the real date; this only decides which message to show first
  const historical = isIsoDate(date) && date < today
  let reason = ''
  if (historical) {
    if (formData.get('ack_history') !== 'on') back('/settings', 'error', `Nothing was changed. ${date} is in the past, so removing it is a historical correction: confirm it and give a reason.`)
    reason = correctionReason(formData, 'reason', `Removing the holiday on ${date}`)
  }
  const { error } = await supabase.rpc('remove_holiday', { p_id: id, p_reason: reason, p_ack_historical: historical })
  if (error) back('/settings', 'error', friendly(error.message))
  nudgeQueuedPlans()
  revalidatePath('/', 'layout')
  back('/settings', 'ok', historical ? 'Holiday removed as a historical correction. The reason is recorded in the audit log.' : 'Holiday removed.')
}

/** Technical organisation settings (System Administrator only, update 0010). Audited in the database. */
export async function saveOrg(formData: FormData) {
  const { supabase } = await requireAdmin()
  const tz = text(formData, 'timezone')
  // BUG-FM-03: the name is required and never shortened or replaced by a default
  const orgName = text(formData, 'org_name')
  if (!orgName) back('/settings', 'error', 'Enter the organisation name. Nothing was saved.')
  if (orgName.length > NAME_MAX) back('/settings', 'error', `The organisation name must be ${NAME_MAX} characters or fewer (${orgName.length} entered). Nothing was saved.`)
  if (!tz) back('/settings', 'error', 'Enter a time zone, for example Asia/Colombo. Nothing was saved.')
  try {
    new Intl.DateTimeFormat('en', { timeZone: tz })
  } catch {
    back('/settings', 'error', 'That time zone is not valid. Example: Asia/Colombo')
  }
  const hoursRaw = text(formData, 'hours_per_day')
  const hours = Number(hoursRaw)
  if (hoursRaw === '' || !Number.isFinite(hours) || hours < 1 || hours > 24) back('/settings', 'error', 'Hours per day must be between 1 and 24.')
  const domain = text(formData, 'allowed_email_domain').replace(/^@/, '').toLowerCase()
  if (domain && !/^[a-z0-9.-]+\.[a-z]{2,}$/.test(domain)) back('/settings', 'error', 'Enter a domain such as mycompany.com, or leave it empty.')
  const { data: saved, error } = await supabase
    .from('org_settings')
    .update({ org_name: orgName, hours_per_day: hours, timezone: tz, allowed_email_domain: domain || null })
    .eq('id', true)
    .select('id')
  if (error) back('/settings', 'error', friendly(error.message))
  if (!saved?.length) back('/settings', 'error', 'Only an active System Administrator can change these settings.')
  nudgeQueuedPlans()
  revalidatePath('/', 'layout')
  back('/settings', 'ok', 'Organisation settings saved.')
}

/** Working-schedule defaults, breaks + timesheet back-dating window (System Administrator only, update 0010). */
export async function saveSchedule(formData: FormData) {
  const { supabase } = await requireAdmin()
  const s = readSchedule(formData)
  if (!s.ok) back('/settings', 'error', s.error)
  // BUG-FM-02: a blank box is an error, not 0
  const backdateRaw = text(formData, 'timesheet_backdate_days')
  const backdate = Number(backdateRaw)
  if (backdateRaw === '' || !Number.isInteger(backdate) || backdate < 0 || backdate > 30) back('/settings', 'error', 'Back-dating must be a whole number of working days between 0 and 30.')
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
  nudgeQueuedPlans()
  revalidatePath('/', 'layout')
  back('/settings', 'ok', 'Working schedule saved. New calculations use it straight away.')
}

/**
 * Set (or replace) a per-employee working-schedule override. HR or CHRO only; the
 * database re-checks the role. A past effective date is a historical correction
 * (BUG-002, update 0012): it needs the acknowledgement and a reason, both enforced
 * again by public.set_employee_schedule(), which also audits previous and new values.
 */
export async function setEmployeeSchedule(formData: FormData) {
  const { supabase, today } = await requireRole('hr', 'chro')
  const user = text(formData, 'user_id')
  const from = text(formData, 'effective_from')
  if (!UUID_RE.test(user) || !isIsoDate(from)) back('/settings', 'error', 'Choose an employee and an effective date.')
  const s = readSchedule(formData)
  if (!s.ok) back('/settings', 'error', s.error)
  const historical = from < today
  const ack = formData.get('ack_history') === 'on'
  // BUG-ST-01: a past effective date rewrites history — show what it touches and require an explicit yes.
  // If the impact cannot be checked, nothing is saved (fail closed, update 0012).
  if (historical && !ack) {
    const { data: impact, error: impErr } = await supabase.rpc('schedule_change_impact', { p_user: user, p_from: from })
    if (impErr) back('/settings', 'error', `The effect of this change could not be checked: ${friendly(impErr.message)} Nothing was saved.`)
    const i = impact as { approved_leave: number; pending_leave: number; timesheets: number } | null
    back('/settings', 'error', `Nothing was saved. ${from} is in the past: this would change the schedule used for ${i?.timesheets ?? 0} submitted or reviewed timesheet(s) and ${i?.approved_leave ?? 0} approved / ${i?.pending_leave ?? 0} pending leave request(s) from that date. Approved leave keeps its recorded days. Tick "This is a historical correction", give a reason, and save again to continue.`)
  }
  const scheduleNote = historical ? correctionReason(formData, 'note', `A schedule effective ${from}`) : note(formData, 'note')
  const { error } = await supabase.rpc('set_employee_schedule', {
    p_user: user,
    p_effective_from: from,
    p_work_days: s.days,
    p_day_start: s.dayStart,
    p_break_start: s.breakStart,
    p_break_end: s.breakEnd,
    p_day_end: s.dayEnd,
    p_note: scheduleNote,
    p_ack_historical: historical && ack,
  })
  if (error) back('/settings', 'error', friendly(error.message))
  nudgeQueuedPlans()
  revalidatePath('/', 'layout')
  back('/settings', 'ok', historical
    ? `Historical correction saved for ${from}. The previous and new schedule and your reason are in the audit log. Leave already approved keeps its recorded days; check "Leave to reconcile" below.`
    : 'Employee schedule saved. Leave already approved keeps its recorded days; check "Leave to reconcile" below for pending or approved requests whose days now differ.')
}

export async function clearEmployeeSchedule(formData: FormData) {
  const { supabase } = await requireRole('hr', 'chro')
  const { error } = await supabase.rpc('clear_employee_schedule', { p_id: text(formData, 'id') })
  if (error) back('/settings', 'error', friendly(error.message))
  nudgeQueuedPlans()
  revalidatePath('/', 'layout')
  back('/settings', 'ok', 'Employee schedule override removed.')
}

/** Reminder settings (System Administrator, update 0015). public.save_reminder_settings checks and audits. */
export async function saveReminders(formData: FormData) {
  const { supabase } = await requireAdmin()
  const wait = Number(text(formData, 'approval_reminder_hours'))
  if (!Number.isInteger(wait) || wait < 1 || wait > 168) back('/settings', 'error', 'Approval reminders must wait between 1 and 168 hours. Nothing was saved.')
  let hour: number
  if (reminderSchedule.kind === 'hourly') {
    const raw = text(formData, 'reminder_hour')
    hour = Number(raw)
    if (!/^\d{1,2}$/.test(raw) || !Number.isInteger(hour) || hour < 0 || hour > 23) back('/settings', 'error', 'Choose a reminder hour between 0 and 23. Nothing was saved.')
  } else {
    // In daily mode the time is not editable. Keep the stored preference for a future
    // hourly deployment; a stale or tampered form must not change it.
    if (formData.has('reminder_hour')) back('/settings', 'error', 'The reminder time is fixed by the daily schedule. Refresh this page and try again.')
    const { data, error } = await supabase.from('org_settings').select('reminder_hour').maybeSingle()
    if (error || !data || !Number.isInteger(data.reminder_hour) || data.reminder_hour < 0 || data.reminder_hour > 23) back('/settings', 'error', 'Reminder settings could not be loaded. Nothing was saved.')
    hour = data.reminder_hour
  }
  const { error } = await supabase.rpc('save_reminder_settings', {
    p_enabled: formData.get('reminders_enabled') === 'on',
    p_hour: hour,
    p_email: formData.get('reminder_email') === 'on',
    p_slack: formData.get('reminder_slack') === 'on',
    p_wait_hours: wait,
  })
  if (error) back('/settings', 'error', isMissingFunction(error.message) ? 'Reminders need database update 0015. Ask whoever manages the database to apply it.' : friendly(error.message))
  revalidatePath('/settings')
  back('/settings', 'ok', 'Reminder settings saved.')
}

/** "Send reminders now": runs today's reminders immediately (ignores the on/off switch and the hour). */
export async function sendRemindersNow() {
  await requireAdmin()
  const { runRemindersNow } = await import('@/lib/reminders/server')
  const { describeRun } = await import('@/lib/reminders/run')
  let msg: string
  let failed = false
  try {
    const r = await runRemindersNow(true)
    msg = describeRun(r)
    if (r.failures.length) { failed = true; msg += ` Problems: ${r.failures.slice(0, 5).join(' · ')}${r.failures.length > 5 ? ' …' : ''}` }
    if (!r.ran) failed = true
  } catch (e) {
    failed = true
    const m = e instanceof Error ? e.message : ''
    msg = isMissingFunction(m) || /reminder/.test(m) ? 'Reminders need database update 0015. Ask whoever manages the database to apply it.' : 'The reminder run failed. Check the server key and try again.'
  }
  revalidatePath('/settings')
  back('/settings', failed ? 'error' : 'ok', msg)
}
