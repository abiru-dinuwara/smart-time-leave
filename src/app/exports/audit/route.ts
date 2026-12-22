import { type NextRequest } from 'next/server'
import { GROUP_FILTER } from '@/lib/reports/audit'
import { csvResponse, textResponse, toCsv, type Cell } from '@/lib/reports/csv'
import { fmtDateTime, isIsoDate } from '@/lib/shared/dates'
import { exportGuard } from '@/lib/reports/exports'

export const dynamic = 'force-dynamic'

const MAX_ROWS = 20000

/** Audit log as CSV with the Audit Logs page filters (active System Administrator only). */
export async function GET(req: NextRequest) {
  const g = await exportGuard(['admin'])
  if ('res' in g) return g.res
  const { supabase, org } = g.ctx
  const { data: active } = await supabase.rpc('is_active_admin')
  if (active !== true) return textResponse(403, 'Only an active System Administrator can download the audit log.')

  const sp = req.nextUrl.searchParams
  const q = (sp.get('q') ?? '').trim().slice(0, 80)
  const group = Object.hasOwn(GROUP_FILTER, sp.get('group') ?? '') ? (sp.get('group') as string) : ''
  const from = isIsoDate(sp.get('from') ?? '') ? (sp.get('from') as string) : ''
  const to = isIsoDate(sp.get('to') ?? '') ? (sp.get('to') as string) : ''

  const rows: Cell[][] = []
  for (let offset = 0; offset < MAX_ROWS; offset += 1000) {
    let query = supabase
      .from('audit_logs')
      .select('id, at, actor_name, action, detail')
      .order('at', { ascending: false })
      .order('id', { ascending: false })
      .range(offset, offset + 999)
    const safe = q.replace(/[,()*%\\:"']/g, ' ').trim()
    if (safe) query = query.or(`action.ilike.%${safe}%,detail.ilike.%${safe}%,actor_name.ilike.%${safe}%`)
    if (group) query = query.or(GROUP_FILTER[group])
    if (from) query = query.gte('at', `${from}T00:00:00Z`)
    if (to) query = query.lt('at', `${to}T23:59:59.999Z`)
    const { data, error } = await query
    if (error) return textResponse(500, 'The audit log could not be read. Try again.')
    const page = (data ?? []) as { at: string; actor_name: string | null; action: string; detail: string }[]
    for (const l of page) rows.push([l.at, fmtDateTime(l.at, org.timezone), l.actor_name ?? 'System', l.action, l.detail])
    if (page.length < 1000) break
  }
  const csv = toCsv(['Timestamp (UTC)', `When (${org.timezone})`, 'Who', 'Action', 'Details'], rows)
  return csvResponse(`audit-log${from ? `_${from}` : ''}${to ? `_to_${to}` : ''}.csv`, csv)
}
