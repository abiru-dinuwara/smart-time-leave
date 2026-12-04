import { requireRole } from '@/lib/auth'
import type { AppContext } from '@/lib/auth'
import { Empty, Field, Flash, Notice, PageHead, one, type SP } from '@/components/ui'
import { fmtDateY, fmtMinutes, minToHHMM } from '@/lib/dates'
import { LEAVE_LABEL, WEEKDAY_LONG, WEEKDAY_SHORT, type EmployeeSchedule, type LeaveType } from '@/lib/types'
import ConfirmButton from '@/components/ConfirmButton'
import SubmitButton from '@/components/SubmitButton'
import { addHoliday, clearEmployeeSchedule, deleteHoliday, saveOrg, savePolicies, saveSchedule, setEmployeeSchedule } from './actions'

export const metadata = { title: 'Settings' }

const ISO_DAYS = [1, 2, 3, 4, 5, 6, 7]

/** Reusable weekday + working-hours inputs for a schedule form. */
function ScheduleFields({
  prefix,
  days,
  dayStart,
  breakStart,
  breakEnd,
  dayEnd,
}: {
  prefix: string
  days: number[]
  dayStart: number
  breakStart: number
  breakEnd: number
  dayEnd: number
}) {
  return (
    <>
      <fieldset className="fld" style={{ border: 0, padding: 0, margin: 0 }}>
        <legend className="lab" style={{ marginBottom: 6 }}>Working days</legend>
        <div className="row" style={{ flexWrap: 'wrap', gap: 10 }}>
          {ISO_DAYS.map((d) => (
            <label key={d} className="row" style={{ gap: 6, alignItems: 'center' }}>
              <input type="checkbox" name="work_days" value={d} defaultChecked={days.includes(d)} aria-label={WEEKDAY_LONG[d]} />
              <span className="sm">{WEEKDAY_SHORT[d]}</span>
            </label>
          ))}
        </div>
      </fieldset>
      <div className="frow">
        <Field label="Day start" htmlFor={`${prefix}-ds`}><input id={`${prefix}-ds`} type="time" name="day_start" defaultValue={minToHHMM(dayStart)} required /></Field>
        <Field label="Break start" htmlFor={`${prefix}-bs`}><input id={`${prefix}-bs`} type="text" name="break_start" pattern="(?:[01][0-9]|2[0-3]):[0-5][0-9]|24:00" defaultValue={minToHHMM(breakStart)} required /></Field>
        <Field label="Break end" htmlFor={`${prefix}-be`}><input id={`${prefix}-be`} type="text" name="break_end" pattern="(?:[01][0-9]|2[0-3]):[0-5][0-9]|24:00" defaultValue={minToHHMM(breakEnd)} required /></Field>
        <Field label="Day end" htmlFor={`${prefix}-de`} hint="Use HH:MM. Enter 24:00 for the end of the day."><input id={`${prefix}-de`} type="text" name="day_end" pattern="(?:[01][0-9]|2[0-3]):[0-5][0-9]|24:00" defaultValue={minToHHMM(dayEnd)} required /></Field>
      </div>
    </>
  )
}

const workedMin = (o: { day_start_min: number; break_start_min: number; break_end_min: number; day_end_min: number }) =>
  o.day_end_min - o.day_start_min - (o.break_end_min - o.break_start_min)

/**
 * Settings (update 0010), split by authority:
 *  - System Administrator: TECHNICAL settings only — organisation name, time zone, allowed
 *    email domain, default working week, working hours, breaks, timesheet back-dating.
 *  - HR and the CHRO: HR BUSINESS policies — leave allowances, company holidays and
 *    employee-specific working schedules. (The administrator does not get these.)
 * The database enforces the same split (org_settings RLS, save_leave_policies, holidays RLS,
 * set_employee_schedule) and audits every change.
 */
export default async function SettingsPage({ searchParams }: { searchParams: SP }) {
  const ctx = await requireRole('admin', 'hr', 'chro')
  const sp = await searchParams
  if (ctx.profile.role === 'admin') return <TechnicalSettings ctx={ctx} sp={sp} />
  return <HrPolicies ctx={ctx} sp={sp} />
}

function TechnicalSettings({ ctx, sp }: { ctx: AppContext; sp: Awaited<SP> }) {
  const { org } = ctx
  return (
    <>
      <PageHead title="System Settings" sub="Technical configuration of the application. Every change is recorded in the audit log." />
      <Flash ok={one(sp.ok)} error={one(sp.error)} />
      <form className="card" action={saveOrg} style={{ marginBottom: 16 }}>
        <div className="ch"><h2>Organisation</h2></div>
        <div className="frow">
          <Field label="Company name"><input name="org_name" defaultValue={org.org_name} maxLength={120} required /></Field>
          <Field label="Nominal hours per day" hint="Used as a rounded summary. The working schedule below is authoritative for exact minutes."><input type="number" step="0.25" min="1" max="24" name="hours_per_day" defaultValue={org.hours_per_day} required /></Field>
          <Field label="Time zone" hint="e.g. Asia/Colombo, Europe/London"><input name="timezone" defaultValue={org.timezone} required /></Field>
          <Field label="Only allow sign-ups from this email domain" hint="e.g. mycompany.com — leave empty to allow any. Accounts you create must use this domain too."><input name="allowed_email_domain" defaultValue={org.allowed_email_domain ?? ''} /></Field>
        </div>
        <SubmitButton pendingLabel="Saving…">Save organisation</SubmitButton>
      </form>

      <form className="card" action={saveSchedule} style={{ marginBottom: 16 }}>
        <div className="ch"><h2>Default working schedule &amp; timesheets</h2></div>
        <p className="hint-line" style={{ marginBottom: 12 }}>
          The company default working week. Hours worked, leave days, half-day amounts and availability are all measured against this (minutes are exact). HR can give individual people a different schedule.
        </p>
        <ScheduleFields prefix="org" days={org.work_days} dayStart={org.day_start_min} breakStart={org.break_start_min} breakEnd={org.break_end_min} dayEnd={org.day_end_min} />
        <div className="frow">
          <Field label="Timesheet back-dating" hint="How many recent working days a timesheet may still be logged for. 0 = today only.">
            <input type="number" min="0" max="30" step="1" name="timesheet_backdate_days" defaultValue={org.timesheet_backdate_days} required />
          </Field>
        </div>
        <ConfirmButton className="btn primary" title="Save the default schedule?"
          message="This changes which days and hours can be booked or backdated. Approved leave keeps its recorded absence."
          confirmLabel="Save working schedule">Save working schedule</ConfirmButton>
      </form>

      <Notice kind="info">Leave allowances, company holidays and employee-specific schedules are HR business policies and are managed by HR and the CHRO.</Notice>
    </>
  )
}

async function HrPolicies({ ctx, sp }: { ctx: AppContext; sp: Awaited<SP> }) {
  const { supabase, today, org } = ctx
  const [polRes, holRes, ovRes, peopleRes] = await Promise.all([
    supabase.from('leave_policies').select('*'),
    supabase.from('holidays').select('*').gte('holiday_date', `${Number(today.slice(0, 4)) - 1}-01-01`).order('holiday_date'),
    supabase
      .from('employee_work_schedules')
      .select('id, user_id, effective_from, work_days, day_start_min, break_start_min, break_end_min, day_end_min, note, created_by, created_at, employee:profiles!user_id(full_name)')
      .order('effective_from', { ascending: false }),
    supabase.from('profiles').select('id, full_name').eq('active', true).not('role', 'in', '(ceo,admin)').order('full_name'),
  ])
  if ([polRes, holRes, ovRes, peopleRes].some((r) => r.error)) throw new Error('Policies and holidays could not be loaded.')
  const policies = new Map(((polRes.data ?? []) as { type: LeaveType; days_per_year: number | null; note: string }[]).map((p) => [p.type, p]))
  const holidays = (holRes.data ?? []) as { id: string; holiday_date: string; name: string }[]
  const overrides = (ovRes.data ?? []) as unknown as (EmployeeSchedule & { employee: { full_name: string } | null })[]
  const people = (peopleRes.data ?? []) as { id: string; full_name: string }[]

  return (
    <>
      <PageHead title="Policies & Holidays" sub="HR business policies used to calculate leave days and balances." />
      <Flash ok={one(sp.ok)} error={one(sp.error)} />

      <div className="grid g2" style={{ marginBottom: 16 }}>
        <form className="card" action={savePolicies}>
          <div className="ch"><h2>Leave allowances (days per year)</h2></div>
          {(Object.keys(LEAVE_LABEL) as LeaveType[]).map((t) => (
            <div className="frow" key={t}>
              <Field label={LEAVE_LABEL[t]} hint="Enter an allowance or select Unlimited leave below.">
                <input type="number" step="0.5" min="0" max="365" name={`days_${t}`} defaultValue={policies.get(t)?.days_per_year ?? ''} />
                <label className="row tight"><input type="checkbox" name={`unlimited_${t}`} defaultChecked={policies.get(t)?.days_per_year === null} /> Unlimited leave</label>
              </Field>
              <Field label="Note"><input name={`note_${t}`} defaultValue={policies.get(t)?.note ?? ''} maxLength={300} /></Field>
            </div>
          ))}
          <ConfirmButton className="btn primary" title="Save leave allowances?"
            message="Selecting Unlimited leave removes the annual cap for that leave type. Changing a cap can affect pending requests."
            confirmLabel="Save policies">Save policies</ConfirmButton>
          <p className="hint-line" style={{ marginTop: 8 }}>Balances are counted per calendar year. Leave that spans a year boundary is split across both years.</p>
        </form>

        <div className="card">
          <div className="ch"><h2>Company holidays</h2></div>
          <form action={addHoliday} className="inline-form" style={{ marginBottom: 12 }}>
            <Field label="Date"><input type="date" name="holiday_date" required /></Field>
            <Field label="Name"><input name="name" maxLength={120} required placeholder="e.g. National Day" /></Field>
            <div className="fld"><SubmitButton pendingLabel="Adding…">Add</SubmitButton></div>
          </form>
          {holidays.length === 0 ? (
            <Empty title="No holidays yet">Holidays are not counted as working days or leave days.</Empty>
          ) : (
            <div className="list">
              {holidays.map((h) => (
                <div className="li" key={h.id}>
                  <div className="grow"><div className="t">{h.name}</div><div className="muted sm">{fmtDateY(h.holiday_date)}</div></div>
                  <form action={deleteHoliday}><input type="hidden" name="id" value={h.id} /><ConfirmButton className="btn s danger" confirmClassName="btn danger-solid" title={`Remove ${h.name}?`} message={<p>Requests submitted from now on will count {h.holiday_date} as a working day. Existing requests are not recalculated.</p>} confirmLabel="Remove holiday">Remove</ConfirmButton></form>
                </div>
              ))}
            </div>
          )}
        </div>
      </div>

      <section className="card" style={{ marginBottom: 16 }}>
        <div className="ch"><h2>Employee working schedules</h2></div>
        <p className="hint-line" style={{ marginBottom: 12 }}>
          Give one person a different working week — for example part-time days or different hours — from an effective date. The newest override on or before a date applies; before any override, the company default is used. Past requests are not recalculated.
        </p>
        <form action={setEmployeeSchedule} style={{ marginBottom: 14 }}>
          <div className="frow">
            <Field label="Employee" required htmlFor="ov-user">
              <select id="ov-user" name="user_id" defaultValue="" required>
                <option value="" disabled>Choose…</option>
                {people.map((p) => <option key={p.id} value={p.id}>{p.full_name}</option>)}
              </select>
            </Field>
            <Field label="Effective from" required htmlFor="ov-from"><input id="ov-from" type="date" name="effective_from" defaultValue={today} required /></Field>
          </div>
          <ScheduleFields prefix="ov" days={org.work_days} dayStart={org.day_start_min} breakStart={org.break_start_min} breakEnd={org.break_end_min} dayEnd={org.day_end_min} />
          <Field label="Note" hint="Optional — shown in the audit trail"><input name="note" maxLength={300} placeholder="e.g. Part-time (Mon–Wed)" /></Field>
          <SubmitButton pendingLabel="Saving…">Save override</SubmitButton>
        </form>

        {overrides.length === 0 ? (
          <Empty title="No individual schedules">Everyone uses the company default working week.</Empty>
        ) : (
          <div className="tw">
            <table>
              <thead><tr><th>Employee</th><th>From</th><th>Days</th><th>Hours</th><th>Note</th><th><span className="sr">Actions</span></th></tr></thead>
              <tbody>
                {overrides.map((o) => (
                  <tr key={o.id}>
                    <td><b>{o.employee?.full_name ?? '—'}</b></td>
                    <td className="nowrap">{fmtDateY(o.effective_from)}</td>
                    <td className="sm">{o.work_days.map((d) => WEEKDAY_SHORT[d]).join(' ')} <span className="muted xs">· {minToHHMM(o.day_start_min)}–{minToHHMM(o.day_end_min)}</span></td>
                    <td className="nowrap">{fmtMinutes(workedMin(o))}/day</td>
                    <td className="sm">{o.note || <span className="muted">—</span>}</td>
                    <td className="right">
                      <form action={clearEmployeeSchedule} className="inline">
                        <input type="hidden" name="id" value={o.id} />
                        <ConfirmButton className="btn s danger" confirmClassName="btn danger-solid" title="Remove this override?" message={<p>{o.employee?.full_name} will go back to the schedule in effect before {fmtDateY(o.effective_from)} (an earlier override, or the company default).</p>} confirmLabel="Remove override">Remove</ConfirmButton>
                      </form>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <Notice kind="info">The company default working week, time zone, back-dating and other technical settings are managed by the System Administrator.</Notice>
    </>
  )
}
