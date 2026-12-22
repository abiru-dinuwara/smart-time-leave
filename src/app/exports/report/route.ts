import type { NextRequest } from 'next/server'
import { exportGuard, dbErrorResponse } from '@/lib/reports/exports'
import { csvResponse, textResponse, toCsv } from '@/lib/reports/csv'
import { toXlsx, xlsxResponse } from '@/lib/reports/xlsx'
import { reportById, reportFileName, reportRows, rpcArgs, type Row } from '@/lib/reports/reports'
import { fetchExecutiveEffort, fetchProjectEffort } from '@/lib/capacity/project-effort'
import { readReportParams } from '@/lib/reports/report-params'

export const dynamic = 'force-dynamic'
export const runtime = 'nodejs'

/**
 * Every HR report download (update 0023), as CSV or XLSX.
 *
 * The rows come from a SECURITY DEFINER database function that checks the caller's role itself and
 * writes an audit entry, and the call is made with the signed-in person's own session — so this
 * route can never widen what someone may see. Filters are validated here before they are sent.
 */
export async function GET(req: NextRequest) {
  const sp = req.nextUrl.searchParams
  const def = reportById(sp.get('id') ?? '')
  if (!def) return textResponse(400, 'Unknown report.')

  const guard = await exportGuard(def.roles)
  if ('res' in guard) return guard.res
  const { ctx } = guard

  const parsed = readReportParams(def, sp, ctx.today)
  if ('error' in parsed) return textResponse(400, parsed.error)
  const format = sp.get('format') === 'xlsx' ? 'xlsx' : 'csv'

  const { data, error } = def.id === 'project_effort'
    ? await fetchProjectEffort(ctx.supabase, parsed.from!, parsed.to!, parsed.project ?? null).then(r => ({ data: r.rows, error: r.error ? { message: r.error } : null }))
    : def.id === 'executive_project_effort' ? await fetchExecutiveEffort(ctx.supabase,rpcArgs(def,parsed)) : await ctx.supabase.rpc(def.rpc, rpcArgs(def, parsed))
  if (error) return dbErrorResponse(error.message, 'The report could not be produced. Please try again.')

  const rows = (data ?? []) as unknown as Row[]
  const headers = def.columns.map((c) => c.label)
  const body = reportRows(def, rows)
  const name = reportFileName(def, parsed, format)
  return format === 'xlsx'
    ? xlsxResponse(name, toXlsx(headers, body, def.title))
    : csvResponse(name, toCsv(headers, body))
}
