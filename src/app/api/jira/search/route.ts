import { type NextRequest } from 'next/server'
import { getContext } from '@/lib/access/auth'
import { jiraConfig, searchJira } from '@/lib/integrations/jira/issue-picker'

export const dynamic = 'force-dynamic'

const json = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } })

/** Search Jira issues for the task picker. Signed-in people who track time only; the Jira connection never leaves the server. */
export async function GET(req: NextRequest) {
  const ctx = await getContext()
  if (!ctx) return json(401, { error: 'Please sign in again.' })
  if (!ctx.profile.tracks_time) return json(403, { error: 'Time tracking is not switched on for your account.' })
  const cfg = jiraConfig()
  if (!cfg) return json(404, { error: 'Jira is not connected.' })
  const res = await searchJira(cfg, req.nextUrl.searchParams.get('q') ?? '')
  return res.ok ? json(200, { issues: res.issues }) : json(502, { error: res.error })
}
