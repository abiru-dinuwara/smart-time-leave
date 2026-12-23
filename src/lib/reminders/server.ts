import 'server-only'
import { createClient } from '@supabase/supabase-js'
import { getSupabaseConfig } from '@/lib/supabase/config'
import { selectKey } from '@/lib/supabase/admin-config'
import { runReminders, type DueRow, type ReminderSettings, type RunResult, type Store } from './run'

/**
 * SERVER-only binding of the reminder run to Supabase (update 0015).
 *
 * Uses the server's service key (the same one as account creation), but exposes only the
 * three things the reminder run needs: read the reminder settings, call
 * public.reminders_due() and call public.record_reminder(). Both functions are granted to
 * the service role only; signed-in users cannot call them. No other table is touched.
 */
function serviceStore(): Store | null {
  const config = getSupabaseConfig()
  const selected = selectKey(process.env)
  if (!config || !selected) return null
  const db = createClient(config.url, selected.key, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    global: { headers: { 'X-Client-Info': 'smart-time-leave-reminders' } },
  })
  return {
    async settings(): Promise<ReminderSettings> {
      const { data, error } = await db
        .from('org_settings')
        .select('org_name, timezone, reminders_enabled, reminder_hour, reminder_email, reminder_slack')
        .maybeSingle()
      if (error || !data) throw new Error(error?.message ?? 'Organisation settings not found')
      return { enabled: data.reminders_enabled, hour: data.reminder_hour, email: data.reminder_email, slack: data.reminder_slack, timezone: data.timezone, orgName: data.org_name }
    },
    async due(date: string): Promise<DueRow[]> {
      const { data, error } = await db.rpc('reminders_due', { p_date: date })
      if (error) throw new Error(error.message)
      return (data ?? []) as DueRow[]
    },
    async record(r) {
      const { data, error } = await db.rpc('record_reminder', {
        p_user: r.user, p_kind: r.kind, p_date: r.date, p_channel: r.channel, p_status: r.status,
        p_detail: r.detail ?? null, p_text: r.text ?? null, p_link: r.link ?? null,
      })
      if (error) throw new Error(error.message)
      return data === true
    },
  }
}

export const remindersConfigured = () => Boolean(getSupabaseConfig() && selectKey(process.env))

/** Run reminders now. `force` ignores the on/off switch and the hour ("Send reminders now"). */
export async function runRemindersNow(force = false): Promise<RunResult> {
  const store = serviceStore()
  if (!store) {
    return { ran: false, reason: 'The server key (SUPABASE_SERVICE_ROLE_KEY or SUPABASE_SECRET_KEY) is not set, so reminders cannot run.', due: 0, inApp: 0, email: { sent: 0, failed: 0 }, slack: { sent: 0, failed: 0 }, failures: [] }
  }
  return runReminders(store, { env: process.env, fetch, force })
}
