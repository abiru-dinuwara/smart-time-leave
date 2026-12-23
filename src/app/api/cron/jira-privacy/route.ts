import { timingSafeEqual } from 'node:crypto'
import { type NextRequest } from 'next/server'
import { jiraDeps, privacyStore } from '@/lib/integrations/jira/runtime'
import { runPrivacyCycle } from '@/lib/integrations/jira/privacy'

export const dynamic = 'force-dynamic'
export const runtime = 'nodejs'

/**
 * Weekly Atlassian Personal Data Reporting run (update 0021). Called by Vercel Cron (vercel.json) or any scheduler
 * with  Authorization: Bearer <CRON_SECRET>. Does nothing (and is safe) when Jira is not configured or nobody connected.
 * Atlassian's cycle period is 7 days per account, so it must not be scheduled more often than weekly.
 */
export async function GET(req: NextRequest) {
  const secret = process.env.CRON_SECRET?.trim()
  if (!secret) return Response.json({ ok: false, error: 'CRON_SECRET is not set on the server.' }, { status: 503 })
  const got = Buffer.from(req.headers.get('authorization') ?? '')
  const want = Buffer.from(`Bearer ${secret}`)
  if (got.length !== want.length || !timingSafeEqual(got, want)) return Response.json({ ok: false, error: 'Unauthorized' }, { status: 401 })

  // An unconfigured Jira integration has nothing to report; it is not a failed provider call.
  const deps = jiraDeps()
  if (!deps.ok) return Response.json({ ok: true, ran: false, reason: 'Jira is not configured on this server.' })
  const store = privacyStore()
  if (!store) return Response.json({ ok: false, error: 'The server database key is missing.' }, { status: 503 })
  try {
    const summary = await runPrivacyCycle(deps.deps, store)
    const failed = summary.stopped === 'error'
    return Response.json({ ok: !failed, ran: true, ...summary }, { status: failed ? 502 : 200 })
  } catch {
    console.error('[jira-privacy] run failed')
    return Response.json({ ok: false, error: 'The Jira privacy report failed. See the server log.' }, { status: 500 })
  }
}
