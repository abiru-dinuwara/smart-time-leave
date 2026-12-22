import { requireRole } from '@/lib/access/auth'
import type { AppContext } from '@/lib/access/auth'
import { TableScroll, Empty, Field, Flash, Notice, PageHead, one, type SP } from '@/components/ui'
import { addDays, fmtDateY, fmtMinutes, minToHHMM } from '@/lib/shared/dates'
import { channelConfig } from '@/lib/reminders/channels'
import { dailyScheduleTime, reminderSchedule } from '@/lib/reminders/schedule'
import { remindersConfigured } from '@/lib/reminders/server'
import { LEAVE_LABEL, WEEKDAY_LONG, WEEKDAY_SHORT, type EmployeeSchedule, type LeaveType } from '@/lib/shared/types'
import ConfirmButton from '@/components/ConfirmButton'
import SubmitButton from '@/components/SubmitButton'
import PolicyAllowance from '@/components/PolicyAllowance'
import { addHoliday, clearEmployeeSchedule, deleteHoliday, saveOrg, savePolicies, saveReminders, saveSchedule, sendRemindersNow, setEmployeeSchedule } from './actions'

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

async function TechnicalSettings({ ctx, sp }: { ctx: AppContext; sp: Awaited<SP> }) {
  const { org, supabase } = ctx
  // Reminder settings + the last 14 days of reminders as counts (update 0015). Read with the
  // administrator's own session; a database without 0015 simply shows a short note.
  const [remRes, logRes] = await Promise.all([
    supabase.from('org_settings').select('reminders_enabled, reminder_hour, reminder_email, reminder_slack, approval_reminder_hours').maybeSingle(),
    supabase.from('reminder_log').select('ref_date, kind, channel, status').gte('ref_date', addDays(ctx.today, -13)).order('ref_date', { ascending: false }).limit(2000),
  ])
  const rem = remRes.error ? null : (remRes.data as { reminders_enabled: boolean; reminder_hour: number; reminder_email: boolean; reminder_slack: boolean; approval_reminder_hours: number } | null)
  const channels = channelConfig(process.env)
  const serverKey = remindersConfigured()
  const tally = new Map<string, { date: string; kind: string; app: number; email: number; slack: number; failed: number }>()
  for (const l of (logRes.data ?? []) as { ref_date: string; kind: string; channel: 'app' | 'email' | 'slack'; status: string }[]) {
    const k = `${l.ref_date}|${l.kind}`
    const t = tally.get(k) ?? { date: l.ref_date, kind: l.kind, app: 0, email: 0, slack: 0, failed: 0 }
    if (l.status === 'sent') t[l.channel]++
    if (l.status === 'failed') t.failed++
    tally.set(k, t)
  }
  return (
    <>
      <PageHead title="System Settings" sub="Technical configuration of the application. Every change is recorded in the audit log." />
      <Flash ok={one(sp.ok)} error={one(sp.error)} />
      <form className="card" action={saveOrg} style={{ marginBottom: 16 }}>
        <div className="ch"><h2>Organisation</h2></div>
        <div className="frow">
          <Field label="Company name" hint="Required, up to 120 characters"><input name="org_name" defaultValue={org.org_name} required /></Field>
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
        <SubmitButton pendingLabel="Saving…">Save working schedule</SubmitButton>
      </form>

      <section className="card" style={{ marginBottom: 16 }} aria-labelledby="rem-h">
        <div className="ch"><h2 id="rem-h">Reminders</h2></div>
        {!rem ? (
          <Notice kind="warn">Reminders need database update 0015 (supabase/migrations/0015_phase1_exports_reminders_capacity.sql).</Notice>
        ) : (
          <>
            <p className="hint-line" style={{ marginBottom: 12 }}>
              Once a day: people who track time and have not submitted today&apos;s timesheet, and approvers with requests waiting too long, get an in-app notification, plus email and Slack if switched on. Nobody gets the same reminder twice in a day. Reminders go only to the person concerned; a Slack channel gets counts, never names.
            </p>
            <form action={saveReminders}>
              <div className="frow">
                <Field label="Reminders"><label className="row tight"><input type="checkbox" name="reminders_enabled" defaultChecked={rem.reminders_enabled} /> Send reminders every working day</label></Field>
                {reminderSchedule.kind === 'hourly' ? (
                  <Field label="Send from (hour)" hint={`0–23, ${org.timezone}; sent on the next hourly run`}><input type="number" min="0" max="23" step="1" name="reminder_hour" defaultValue={rem.reminder_hour} required /></Field>
                ) : (
                  <Field label="Scheduled reminder time" hint={`Daily hosting schedule; actual execution time may vary. Custom hours require an hourly scheduler.`}>
                    <span className="sm">{dailyScheduleTime(reminderSchedule, org.timezone)} ({org.timezone})</span>
                  </Field>
                )}
                <Field label="Remind approvers after (hours)" hint="A request waiting longer than this triggers a reminder (1–168)"><input type="number" min="1" max="168" step="1" name="approval_reminder_hours" defaultValue={rem.approval_reminder_hours} required /></Field>
              </div>
              <div className="frow">
                <Field label="Email" hint={channels.email.ready ? `Sent from ${channels.email.from}` : `Not configured on the server: ${channels.email.missing.join(', ')}`}>
                  <label className="row tight"><input type="checkbox" name="reminder_email" defaultChecked={rem.reminder_email} /> Also send by email</label>
                </Field>
                <Field label="Slack" hint={channels.slack.mode === 'bot' ? 'Direct message to each person (matched by email)' : channels.slack.mode === 'webhook' ? 'One summary with counts to the webhook channel' : `Not configured on the server: ${channels.slack.missing.join(', ')}`}>
                  <label className="row tight"><input type="checkbox" name="reminder_slack" defaultChecked={rem.reminder_slack} /> Also send to Slack</label>
                </Field>
              </div>
              <div className="row">
                <SubmitButton pendingLabel="Saving…">Save reminder settings</SubmitButton>
              </div>
            </form>
            <form action={sendRemindersNow} className="row" style={{ marginTop: 12 }}>
              <SubmitButton className="btn" pendingLabel="Sending…">Send reminders now</SubmitButton>
              <span className="hint-line">Runs today&apos;s reminders immediately, even if switched off, without reminding anyone twice.</span>
            </form>
            {(!serverKey || !channels.cronSecret) && (
              <Notice kind="warn" title="Server set-up needed for automatic reminders">
                {!serverKey && <span style={{ display: 'block' }}>Set SUPABASE_SERVICE_ROLE_KEY (or SUPABASE_SECRET_KEY) on the server.</span>}
                {!channels.cronSecret && <span style={{ display: 'block' }}>Set CRON_SECRET on the server so the daily job (vercel.json → /api/cron/reminders) is accepted.</span>}
              </Notice>
            )}
            {tally.size > 0 && (
              <TableScroll label="Reminders sent in the last 14 days" bordered>
                <table>
                  <thead><tr><th>Date</th><th>Reminder</th><th className="num">In app</th><th className="num">Email</th><th className="num">Slack</th><th className="num">Failed</th></tr></thead>
                  <tbody>
                    {Array.from(tally.values()).map((t) => (
                      <tr key={`${t.date}|${t.kind}`}><td>{t.date}</td><td>{t.kind === 'timesheet_missing' ? 'Timesheet not submitted' : 'Approvals waiting'}</td><td className="num">{t.app}</td><td className="num">{t.email}</td><td className="num">{t.slack}</td><td className="num">{t.failed || ''}</td></tr>
                    ))}
                  </tbody>
                </table>
              </TableScroll>
            )}
          </>
        )}
      </section>

      <Notice kind="info">Leave allowances, company holidays and employee-specific schedules are HR business policies and are managed by HR and the CHRO.</Notice>
    </>
  )
}

async function HrPolicies({ ctx, sp }: { ctx: AppContext; sp: Awaited<SP> }) {
  const { supabase, today, org } = ctx
  const [polRes, holRes, ovRes, peopleRes, driftRes] = await Promise.all([
    supabase.from('leave_policies').select('*'),
    supabase.from('holidays').select('*').gte('holiday_date', `${Number(today.slice(0, 4)) - 1}-01-01`).order('holiday_date'),
    supabase
      .from('employee_work_schedules')
      .select('id, user_id, effective_from, work_days, day_start_min, break_start_min, break_end_min, day_end_min, note, created_by, created_at, employee:profiles!user_id(full_name)')
      .order('effective_from', { ascending: false }),
    supabase.from('profiles').select('id, full_name').eq('active', true).not('role', 'in', '(ceo,admin)').order('full_name'),
    supabase.rpc('leave_schedule_drift'),
  ])
  const drift = (driftRes.data ?? []) as { leave_request_id: string; full_name: string; type: LeaveType; start_date: string; end_date: string; status: string; recorded_days: number; current_days: number }[]
  const loadErrors = [polRes.error && 'leave policies', holRes.error && 'holidays', ovRes.error && 'employee schedules', peopleRes.error && 'people', driftRes.error && 'leave to reconcile'].filter(Boolean) as string[]
  const { data: holImpactData } = await supabase.rpc('holiday_change_impact', { p_dates: ((holRes.data ?? []) as { holiday_date: string }[]).map((h) => h.holiday_date) })
  const holImpact = new Map(((holImpactData ?? []) as { holiday_date: string; approved_leave: number; pending_leave: number; approved_timesheets: number }[]).map((i) => [i.holiday_date, i]))
  const policies = new Map(((polRes.data ?? []) as { type: LeaveType; days_per_year: number | null; note: string }[]).map((p) => [p.type, p]))
  const holidays = (holRes.data ?? []) as { id: string; holiday_date: string; name: string }[]
  const overrides = (ovRes.data ?? []) as unknown as (EmployeeSchedule & { employee: { full_name: string } | null })[]
  const people = (peopleRes.data ?? []) as { id: string; full_name: string }[]

  return (
    <>
      <PageHead title="Policies & Holidays" sub="HR business policies used to calculate leave days and balances." />
      <Flash ok={one(sp.ok)} error={one(sp.error)} />
      {loadErrors.length > 0 && <Notice kind="bad">Some settings could not be loaded ({loadErrors.join(', ')}). Do not save the affected forms until the page loads correctly — refresh to try again.</Notice>}

      <div className="grid g2" style={{ marginBottom: 16 }}>
        <form className="card" action={savePolicies}>
          <div className="ch"><h2>Leave allowances (days per year)</h2></div>
          {(Object.keys(LEAVE_LABEL) as LeaveType[]).map((t) => {
            const unlimited = policies.has(t) && policies.get(t)!.days_per_year == null
            return (
              <div className="frow" key={t}>
                <PolicyAllowance type={t} label={LEAVE_LABEL[t]} days={policies.get(t)?.days_per_year ?? null} unlimited={unlimited} />
                <Field label="Note" hint="Up to 300 characters" htmlFor={`pn-${t}`}><input id={`pn-${t}`} name={`note_${t}`} defaultValue={policies.get(t)?.note ?? ''} /></Field>
              </div>
            )
          })}
          <label className="check sm" style={{ margin: '6px 0 10px' }}><input type="checkbox" name="ack_impact" /> I understand that a lower allowance can leave people over their limit, and I authorise this as an exception (it is recorded in the audit log; approved leave is not changed; new requests over the limit are refused).</label>
          <SubmitButton pendingLabel="Saving…">Save policies</SubmitButton>
          <p className="hint-line" style={{ marginTop: 8 }}>Balances are counted per calendar year. Approved leave keeps the days recorded when it was approved; leave that spans a year boundary is counted in each year by the employee&apos;s working schedule.</p>
        </form>

        <div className="card">
          <div className="ch"><h2>Company holidays</h2></div>
          <form action={addHoliday} className="inline-form" style={{ marginBottom: 12 }}>
            <Field label="Date"><input type="date" name="holiday_date" required /></Field>
            <Field label="Name" hint="Up to 120 characters"><input name="name" required placeholder="e.g. National Day" /></Field>
            <div className="fld"><SubmitButton pendingLabel="Adding…">Add</SubmitButton></div>
            <label className="check xs" style={{ flexBasis: '100%' }}><input type="checkbox" name="ack_impact" /> I understand this date may already have leave or timesheets (you will be told first if it does).</label>
            <label className="check xs" style={{ flexBasis: '100%' }}><input type="checkbox" name="ack_history" /> This is a historical correction (only for a date before today — a reason is then required).</label>
            <div style={{ flexBasis: '100%' }}><Field label="Reason" hint="Required for a date before today (at least 10 characters, up to 300) — recorded in the audit log"><input name="reason" placeholder="e.g. Office was closed for the national election" /></Field></div>
          </form>
          {holidays.length === 0 ? (
            <Empty title="No holidays yet">Holidays are not counted as working days or leave days.</Empty>
          ) : (
            <div className="list">
              {holidays.map((h) => (
                <div className="li holiday-item" key={h.id}>
                  <div className="holiday-summary"><div className="t">{h.name}</div><div className="muted sm">{fmtDateY(h.holiday_date)}</div></div>
                  {h.holiday_date < today ? (
                    <form action={deleteHoliday} className="holiday-remove-form">
                      <input type="hidden" name="id" value={h.id} />
                      <input type="hidden" name="holiday_date" value={h.holiday_date} />
                      <Field label="Reason (past date)" htmlFor={`holiday-reason-${h.id}`}>
                        <input id={`holiday-reason-${h.id}`} name="reason" aria-label={`Reason for removing ${h.name} (past date)`} placeholder="Reason for removing this holiday" />
                      </Field>
                      <ConfirmButton className="btn s danger" confirmClassName="btn danger-solid" name="ack_history" value="on" requireField="reason" requireMessage="This holiday is in the past. Give a reason (at least 10 characters) before removing it." title={`Historical correction: remove ${h.name}?`} message={<><p>{h.holiday_date} is in the past. Removing it is a <b>historical correction</b>: the date becomes a working day for new calculations, and your reason is recorded in the audit log. Approved leave keeps the days recorded when it was approved; approved timesheets are not changed.</p>{(() => { const i = holImpact.get(h.holiday_date); return i && i.approved_leave + i.pending_leave + i.approved_timesheets > 0 ? <p><b>Affected now:</b> {i.approved_leave} approved and {i.pending_leave} pending leave request(s), {i.approved_timesheets} approved timesheet(s).</p> : <p>No leave or approved timesheets on this date.</p> })()}</>} confirmLabel="Confirm historical correction">Remove</ConfirmButton></form>
                  ) : (
                  <form action={deleteHoliday}><input type="hidden" name="id" value={h.id} /><input type="hidden" name="holiday_date" value={h.holiday_date} /><ConfirmButton className="btn s danger" confirmClassName="btn danger-solid" title={`Remove ${h.name}?`} message={<><p>{h.holiday_date} becomes a working day for new calculations. Approved leave keeps the days recorded when it was approved; pending requests covering this date will need changes before they can be approved.</p>{(() => { const i = holImpact.get(h.holiday_date); return i && i.approved_leave + i.pending_leave + i.approved_timesheets > 0 ? <p><b>Affected now:</b> {i.approved_leave} approved and {i.pending_leave} pending leave request(s), {i.approved_timesheets} approved timesheet(s).</p> : <p>No leave or approved timesheets on this date.</p> })()}</>} confirmLabel="Remove holiday">Remove</ConfirmButton></form>
                  )}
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
          <Field label="Note / reason" hint="Optional for today or a later date. Required for a past effective date: explain what was wrong (at least 10 characters, up to 300). Recorded in the audit trail."><input name="note" placeholder="e.g. Part-time (Mon–Wed)" /></Field>
          <label className="check sm" style={{ margin: '6px 0 10px' }}><input type="checkbox" name="ack_history" /> This is a historical correction (only needed when the effective date is in the past; a reason is then required).</label>
          <SubmitButton pendingLabel="Saving…">Save override</SubmitButton>
        </form>

        {overrides.length === 0 ? (
          <Empty title="No individual schedules">Everyone uses the company default working week.</Empty>
        ) : (
          <TableScroll label="Individual schedules">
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
                      {o.effective_from < today ? (
                        <span className="muted xs" title="Schedules already in effect are history used by past timesheets and leave. Add a new schedule from today or later to change it.">In effect — kept as history</span>
                      ) : (
                        <form action={clearEmployeeSchedule} className="inline">
                          <input type="hidden" name="id" value={o.id} />
                          <ConfirmButton className="btn s danger" confirmClassName="btn danger-solid" title="Remove this scheduled change?" message={<p>It has not taken effect yet. {o.employee?.full_name} will keep the schedule in effect before {fmtDateY(o.effective_from)} (an earlier override, or the company default).</p>} confirmLabel="Remove">Remove</ConfirmButton>
                        </form>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableScroll>
        )}
      </section>

      <section className="card" style={{ marginBottom: 16 }}>
        <div className="ch"><h2>Leave to reconcile</h2><span className="muted sm">{drift.length}</span></div>
        <p className="hint-line" style={{ marginBottom: 10 }}>
          Current and future pending or approved leave whose recorded days differ from today&apos;s calculation (after a holiday or schedule change). Nothing is recalculated automatically: approved leave keeps its recorded consumption; a pending request can only be approved after the requester resubmits it.
        </p>
        {driftRes.error ? (
          <Notice kind="bad">This list could not be loaded.</Notice>
        ) : drift.length === 0 ? (
          <Empty title="Nothing to reconcile" icon="check">Every current request matches today&apos;s schedules and holidays.</Empty>
        ) : (
          <TableScroll label="Leave to reconcile">
            <table>
              <thead><tr><th>Employee</th><th>Leave</th><th>Status</th><th className="num">Recorded</th><th className="num">Now</th></tr></thead>
              <tbody>
                {drift.map((d) => (
                  <tr key={d.leave_request_id}>
                    <td><b>{d.full_name}</b></td>
                    <td className="sm">{LEAVE_LABEL[d.type]} · {fmtDateY(d.start_date)} – {fmtDateY(d.end_date)}</td>
                    <td className="sm">{d.status}</td>
                    <td className="num">{d.recorded_days}</td>
                    <td className="num">{d.current_days}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableScroll>
        )}
      </section>

      <Notice kind="info">The company default working week, time zone, back-dating and other technical settings are managed by the System Administrator.</Notice>
    </>
  )
}
