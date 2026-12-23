import { timingSafeEqual } from 'node:crypto'
import { type NextRequest } from 'next/server'
import { processQueuedPlans } from '@/lib/project-replan-server'
import { describeRun } from '@/lib/reminders/run'
import { runRemindersNow } from '@/lib/reminders/server'
import { runLeaveCalendarSync } from '@/lib/integrations/google/runtime'

export const dynamic = 'force-dynamic'
export const runtime = 'nodejs'

/**
 * Scheduled reminder run (update 0015). Called by Vercel Cron (vercel.json) or any
 * scheduler with the header  Authorization: Bearer <CRON_SECRET>.
 * The daily schedule sends on its single run; hourly scheduling respects the chosen
 * local hour. Repeated calls remain safe through the database's once-per-day lock.
 */
export async function GET(req: NextRequest) {
  const secret = process.env.CRON_SECRET?.trim()
  if (!secret) return Response.json({ ok: false, error: 'CRON_SECRET is not set on the server.' }, { status: 503 })
  const got = Buffer.from(req.headers.get('authorization') ?? '')
  const want = Buffer.from(`Bearer ${secret}`)
  if (got.length !== want.length || !timingSafeEqual(got, want)) return Response.json({ ok: false, error: 'Unauthorized' }, { status: 401 })

  try {
    // The existing scheduled job also drains pending project replans and leave calendar work.
    const projectPlans = await processQueuedPlans()
    let calendar: Awaited<ReturnType<typeof runLeaveCalendarSync>> = null
    // bounded: whatever is left over is picked up by the next run or by the employee's Retry
    for (let pass = 0; pass < 8; pass++) {
      const r = await runLeaveCalendarSync({ limit: 50 })
      if (!r) break
      calendar = calendar
        ? { claimed: calendar.claimed + r.claimed, created: calendar.created + r.created, updated: calendar.updated + r.updated,
            deleted: calendar.deleted + r.deleted, retrying: calendar.retrying + r.retrying, failed: calendar.failed + r.failed }
        : r
      if (r.claimed < 50) break
    }
    const result = await runRemindersNow(false)
    // A missing server key is a set-up error the scheduler should report, not a quiet "nothing to do".
    const misconfigured = !result.ran && /server key/.test(result.reason ?? '')
    return Response.json({ ok: !misconfigured && !projectPlans.error, summary: describeRun(result), ...result, failures: result.failures.length, leaveCalendar: calendar, projectPlans }, { status: misconfigured || projectPlans.error ? 503 : 200 })
  } catch (e) {
    console.error('[reminders] run failed:', e instanceof Error ? e.message : 'unknown error')
    return Response.json({ ok: false, error: 'The reminder run failed. See the server log.' }, { status: 500 })
  }
}
