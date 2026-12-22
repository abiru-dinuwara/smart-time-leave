// One reminder run (update 0015). Pure orchestration over a small Store interface so it
// can be tested without a database; lib/reminders/server.ts binds it to Supabase.
//
// Rules:
//  * Off unless a System Administrator switched reminders on (System Settings).
//  * The daily scheduler sends on its single invocation; an hourly scheduler honours
//    the chosen company-local hour. Repeated runs remain safe (database deduplication).
//  * In-app notification first: record_reminder(app) is the "lock". If another run
//    recorded it first, this run skips that person entirely.
//  * Email and Slack direct messages go to the person only. A Slack channel webhook gets
//    a single summary with counts, never names.

import { reminderSchedule, type ReminderSchedule } from './schedule'
import { absolute, channelConfig, sendEmail, sendSlackDM, sendSlackSummary, type Env, type Fetch } from './channels'

export type Kind = 'timesheet_missing' | 'approvals_waiting'
export type Channel = 'app' | 'email' | 'slack'

export interface ReminderSettings {
  enabled: boolean
  hour: number
  email: boolean
  slack: boolean
  timezone: string
  orgName: string
}

export interface DueRow {
  user_id: string
  email: string
  full_name: string
  kind: Kind
  item_count: number
  message: string
  link: string
}

export interface Store {
  settings(): Promise<ReminderSettings>
  due(date: string): Promise<DueRow[]>
  record(r: { user: string; kind: Kind; date: string; channel: Channel; status: 'sent' | 'failed' | 'skipped'; detail?: string; text?: string; link?: string }): Promise<boolean>
}

export interface RunResult {
  ran: boolean
  reason?: string
  date?: string
  due: number
  inApp: number
  email: { sent: number; failed: number }
  slack: { sent: number; failed: number; summary?: boolean }
  failures: string[]
}

const SUBJECT: Record<Kind, string> = {
  timesheet_missing: 'Reminder: submit today’s timesheet',
  approvals_waiting: 'Reminder: requests are waiting for your decision',
}

export function localParts(now: Date, tz: string): { date: string; hour: number } {
  try {
    const p = new Intl.DateTimeFormat('en-CA', { timeZone: tz, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', hourCycle: 'h23' }).formatToParts(now)
    const g = (t: string) => p.find((x) => x.type === t)?.value ?? ''
    return { date: `${g('year')}-${g('month')}-${g('day')}`, hour: Number(g('hour')) }
  } catch {
    return { date: now.toISOString().slice(0, 10), hour: now.getUTCHours() }
  }
}

export async function runReminders(store: Store, opts: { env: Env; fetch: Fetch; now?: Date; force?: boolean; schedule?: ReminderSchedule }): Promise<RunResult> {
  const empty: RunResult = { ran: false, due: 0, inApp: 0, email: { sent: 0, failed: 0 }, slack: { sent: 0, failed: 0 }, failures: [] }
  const s = await store.settings()
  if (!s.enabled && !opts.force) return { ...empty, reason: 'Reminders are switched off in System Settings.' }
  const { date, hour } = localParts(opts.now ?? new Date(), s.timezone)
  // A daily cron cannot wait for another invocation later today. Only an hourly job
  // can safely enforce a configurable threshold; the daily time is fixed by vercel.json.
  if (!opts.force && (opts.schedule ?? reminderSchedule).kind === 'hourly' && hour < s.hour) return { ...empty, reason: `Not yet: reminders go out from ${String(s.hour).padStart(2, '0')}:00 (${s.timezone}).`, date }

  const cfg = channelConfig(opts.env)
  const rows = await store.due(date)
  const out: RunResult = { ...empty, ran: true, date, due: rows.length }
  const counts: Record<Kind, number> = { timesheet_missing: 0, approvals_waiting: 0 }

  for (const r of rows) {
    const link = absolute(cfg.appUrl, r.link)
    const won = await store.record({ user: r.user_id, kind: r.kind, date, channel: 'app', status: 'sent', text: r.message, link: r.link })
    if (!won) continue // another run reminded this person already
    out.inApp++
    counts[r.kind]++

    if (s.email) {
      if (cfg.email.ready) {
        const res = await sendEmail(opts.fetch, opts.env, { to: r.email, subject: `${SUBJECT[r.kind]} — ${s.orgName}`, text: `Hello ${r.full_name.split(' ')[0]},\n\n${r.message}`, link })
        await store.record({ user: r.user_id, kind: r.kind, date, channel: 'email', status: res.ok ? 'sent' : 'failed', detail: res.detail })
        if (res.ok) out.email.sent++
        else { out.email.failed++; out.failures.push(`Email to ${r.full_name}: ${res.detail}`) }
      } else {
        await store.record({ user: r.user_id, kind: r.kind, date, channel: 'email', status: 'skipped', detail: `Not configured: ${cfg.email.missing.join(', ')}` })
      }
    }
    if (s.slack && cfg.slack.mode === 'bot') {
      const res = await sendSlackDM(opts.fetch, opts.env, r.email, link ? `${r.message} <${link}|Open Smart Time & Leave>` : r.message)
      await store.record({ user: r.user_id, kind: r.kind, date, channel: 'slack', status: res.ok ? 'sent' : 'failed', detail: res.detail })
      if (res.ok) out.slack.sent++
      else { out.slack.failed++; out.failures.push(`Slack to ${r.full_name}: ${res.detail}`) }
    }
  }

  if (s.slack && cfg.slack.mode === 'webhook' && out.inApp > 0) {
    const parts: string[] = []
    if (counts.timesheet_missing) parts.push(`${counts.timesheet_missing} ${counts.timesheet_missing === 1 ? 'person has' : 'people have'} not submitted today’s timesheet`)
    if (counts.approvals_waiting) parts.push(`${counts.approvals_waiting} approver${counts.approvals_waiting === 1 ? ' has' : 's have'} requests waiting`)
    const text = `:bell: ${s.orgName} reminders for ${date}: ${parts.join('; ')}. Everyone concerned has a notification in the app${cfg.appUrl ? ` (${cfg.appUrl})` : ''}.`
    const res = await sendSlackSummary(opts.fetch, opts.env, text)
    out.slack.summary = res.ok
    if (res.ok) out.slack.sent++
    else { out.slack.failed++; out.failures.push(`Slack summary: ${res.detail}`) }
  }
  return out
}

/** One line for the System Administrator. */
export function describeRun(r: RunResult): string {
  if (!r.ran) return r.reason ?? 'Nothing was sent.'
  if (r.inApp === 0) return `Nobody needs a reminder right now (${r.date}). Anyone already reminded today is not reminded again.`
  const bits = [`${r.inApp} in-app reminder${r.inApp === 1 ? '' : 's'}`]
  if (r.email.sent || r.email.failed) bits.push(`${r.email.sent} email${r.email.sent === 1 ? '' : 's'}${r.email.failed ? ` (${r.email.failed} failed)` : ''}`)
  if (r.slack.sent || r.slack.failed) bits.push(`${r.slack.sent} Slack message${r.slack.sent === 1 ? '' : 's'}${r.slack.failed ? ` (${r.slack.failed} failed)` : ''}`)
  return `Sent for ${r.date}: ${bits.join(', ')}.`
}
