import Link from 'next/link'
import type { AppContext } from '@/lib/auth'
import { Badge, Card, Empty, Notice, TableScroll, Stat, one } from '@/components/ui'
import { Icon } from '@/components/Icon'
import { LEAVE_TYPES, REPORTS, reportById, reportRows, rpcArgs, TIMESHEET_STATUSES, type ReportDef, type Row } from '@/lib/reports'
import { effortTotals, fetchExecutiveEffort, fetchProjectEffort, signedEffort, type ProjectEffortRow } from '@/lib/project-effort'
import { defaultParams, lastMonth, readReportParams } from '@/lib/report-params'
import { fmtMinutes } from '@/lib/dates'
import { LEAVE_LABEL, type LeaveType } from '@/lib/types'

const PREVIEW_ROWS = 25

/**
 * Pick a report, set the filters, look at the first rows, then download the whole thing.
 * Preview and downloads use the same validated filters and report query. The data may
 * change between requests, so a later download reflects the current database state.
 */
export default async function ReportBuilder({
  ctx, reports, sp,
}: { ctx: AppContext; reports: ReportDef[]; sp: Record<string, string | string[] | undefined> }) {
  const { supabase, profile, today } = ctx
  const chosen = reportById(one(sp.report) ?? '') ?? (reports.length === 1 ? reports[0] : null)
  const def = chosen && reports.some((r) => r.id === chosen.id) ? chosen : null

  // HR/CHRO need only project labels for timesheet report filters, never project-management records.
  const projectOptions = () => {
    let projectQuery = profile.role === 'ceo' ? supabase.rpc('executive_project_catalog').order('code')
      : profile.role === 'hr' || profile.role === 'chro' ? supabase.rpc('hr_project_report_options').order('code')
      : supabase.from('projects').select('id, code, name, status').order('code')
    if (profile.role === 'pm') projectQuery = projectQuery.eq('pm_id', profile.id)
    if (def?.id !== 'project_effort' && def?.id !== 'executive_project_effort') projectQuery = projectQuery.eq('status', 'active')
    return projectQuery
  }
  const [deptRes, projRes, peopleRes] = await Promise.all([
    def?.filters.includes('department') ? supabase.rpc('report_departments') : Promise.resolve({ data: null }),
    def?.filters.includes('project')
      ? projectOptions()
      : Promise.resolve({ data: null }),
    def?.filters.includes('employee')
      ? supabase.from('profiles').select('id, full_name, emp_no').eq('active', true).order('full_name').limit(500)
      : Promise.resolve({ data: null }),
  ])
  const departments = (deptRes.data ?? []) as { department: string; people: number }[]
  const projects = (projRes.data ?? []) as { id: string; code: string; name: string; status: string }[]
  const people = (peopleRes.data ?? []) as { id: string; full_name: string; emp_no: string | null }[]

  const query = new URLSearchParams()
  for (const [k, v] of Object.entries(sp)) {
    // Preserve repeated and explicitly empty values so preview and downloads use identical validation.
    for (const value of Array.isArray(v) ? v : v === undefined ? [] : [v]) query.append(k, value)
  }
  const parsed = def ? readReportParams(def, query, today) : null
  const params = parsed && !('error' in parsed) ? parsed : def ? defaultParams(def, today) : null
  const paramError = parsed && 'error' in parsed ? parsed.error : null

  let rows: Row[] = []
  let error: string | null = null
  if (def && params && !paramError && one(sp.preview) === '1') {
    const res = def.id === 'project_effort'
      ? await fetchProjectEffort(supabase, params.from!, params.to!, params.project ?? null).then(r => ({data: r.rows, error: r.error ? { message: r.error } : null}))
      : def.id === 'executive_project_effort' ? await fetchExecutiveEffort(supabase,rpcArgs(def,params)) : await supabase.rpc(def.rpc, rpcArgs(def, params))
    if (res.error) {
      error = /could not find the function|does not exist|PGRST202/i.test(res.error.message)
        ? 'This report needs the latest database updates (0023, 0027 and 0028). Ask whoever manages the database to apply it.'
        : /Only HR|Not allowed/i.test(res.error.message)
          ? 'Your role cannot run this report.'
          : 'The report could not be produced. Please try again.'
    } else {
      rows = (res.data ?? []) as Row[]
    }
  }

  const downloadQs = (format: 'csv' | 'xlsx') => {
    const u = new URLSearchParams(query)
    if (params?.from) u.set('from', params.from)
    if (params?.to) u.set('to', params.to)
    u.delete('preview')
    u.set('id', def?.id ?? '')
    u.set('format', format)
    return `/exports/report?${u.toString()}`
  }
  const previewed = one(sp.preview) === '1' && def && !paramError && !error && !('error' in projRes && projRes.error)
  const pmTotals = profile.role === 'pm' && previewed && def.id === 'project_effort' ? effortTotals(rows as unknown as ProjectEffortRow[]) : null
  // The preview shows only the first rows; the download endpoint requests the whole filtered report.
  const body = def ? reportRows(def, rows.slice(0, PREVIEW_ROWS)) : []
  const previewValue = (index: number, key: string) => String(body[index]?.[def?.columns.findIndex(c => c.key === key) ?? -1] ?? '')
  const lm = lastMonth(today)

  return (
    <Card title={profile.role === 'pm' ? 'Project effort report' : 'Build a report'} className="mb report-builder">
      <form method="get" action="/reports">
        <input type="hidden" name="preview" value="1" />
        <div className="filter-grid">
          {profile.role === 'pm' && def?.id === 'project_effort' ? <input type="hidden" name="report" value="project_effort"/> : <div className="fld">
            <label htmlFor="rb-report">Report</label>
            <select id="rb-report" name="report" defaultValue={def?.id ?? ''}>
              <option value="">Choose a report…</option>
              {reports.map((r) => <option key={r.id} value={r.id}>{r.title}</option>)}
            </select>
          </div>}

          {def?.filters.includes('range') && (
            <>
              <div className="fld">
                <label htmlFor="rb-from">From</label>
                <input id="rb-from" type="date" name="from" defaultValue={params?.from ?? lm.from} required />
              </div>
              <div className="fld">
                <label htmlFor="rb-to">To</label>
                <input id="rb-to" type="date" name="to" defaultValue={params?.to ?? lm.to} required />
              </div>
            </>
          )}
          {def?.filters.includes('year') && (
            <div className="fld">
              <label htmlFor="rb-year">Year</label>
              <select id="rb-year" name="year" defaultValue={String(params?.year ?? today.slice(0, 4))}>
                {[0, -1, -2, 1].map((d) => Number(today.slice(0, 4)) + d).sort((a, b) => b - a)
                  .map((y) => <option key={y} value={y}>{y}</option>)}
              </select>
            </div>
          )}
          {def?.filters.includes('status') && (
            <div className="fld">
              <label htmlFor="rb-status">Status</label>
              <select id="rb-status" name="status" defaultValue={params?.status ?? 'approved'}>
                {TIMESHEET_STATUSES.map(([k, l]) => <option key={k} value={k}>{l}</option>)}
              </select>
            </div>
          )}
          {def?.filters.includes('leave_type') && (
            <div className="fld">
              <label htmlFor="rb-type">Leave type</label>
              <select id="rb-type" name="leave_type" defaultValue={params?.leaveType ?? ''}>
                <option value="">Every type</option>
                {LEAVE_TYPES.map((t) => <option key={t} value={t}>{LEAVE_LABEL[t as LeaveType] ?? t}</option>)}
              </select>
            </div>
          )}
          {def?.filters.includes('department') && (
            <div className="fld">
              <label htmlFor="rb-dept">Department</label>
              <select id="rb-dept" name="department" defaultValue={params?.department ?? ''}>
                <option value="">Every department</option>
                {departments.map((d) => <option key={d.department} value={d.department}>{d.department} ({d.people})</option>)}
              </select>
            </div>
          )}
          {def?.filters.includes('project') && (
            <div className="fld">
              <label htmlFor="rb-project">Project</label>
              <select id="rb-project" name="project" defaultValue={params?.project ?? ''}>
                <option value="">Every project</option>
                {projects.map((p) => <option key={p.id} value={p.id}>{p.code} — {p.name}{p.status === 'archived' ? ' (Archived)' : ''}</option>)}
              </select>
            </div>
          )}
          {def?.filters.includes('employee') && (
            <div className="fld">
              <label htmlFor="rb-emp">Employee</label>
              <select id="rb-emp" name="employee" defaultValue={params?.employee ?? ''}>
                <option value="">Everyone</option>
                {people.map((p) => <option key={p.id} value={p.id}>{p.full_name}{p.emp_no ? ` (${p.emp_no})` : ''}</option>)}
              </select>
            </div>
          )}
        </div>

        <div className="row" style={{ marginTop: 10 }}>
          <button className="btn primary" type="submit" ><Icon name="filter" size={15} /> {def ? "Preview" : "Choose report"}</button>
          {previewed && (
            <>
              <a className="btn" href={downloadQs('csv')}><Icon name="download" size={15} /> Download CSV</a>
              <a className="btn" href={downloadQs('xlsx')}><Icon name="download" size={15} /> Download Excel</a>
            </>
          )}
        </div>
      </form>

      {def && (
        <details className="report-notes pm-disclosure mt"><summary>What this report includes <Icon name="right" size={14}/></summary>
          <p className="sm" style={{ marginTop: 12 }}>{def.description}</p>
          <ul className="muted xs" style={{ listStyle: 'disc', paddingLeft: 18 }}>
            {def.notes.map((n) => <li key={n}>{n}</li>)}
          </ul>
        </details>
      )}

      {'error' in projRes && projRes.error && <Notice kind="bad">Project filters could not be loaded. Refresh before exporting.</Notice>}
      {paramError && <Notice kind="warn">{paramError} No report was generated. Review the filters and preview again.</Notice>}
      {error && <Notice kind="bad">{error}</Notice>}

      {!def && (
        <Empty title="Choose a report" icon="file">
          Pick a report above, set the dates and filters, then preview it before you download.
          {reports.length < REPORTS.length && <> Reports you cannot see here are not available to your role.</>}
        </Empty>
      )}

      {previewed && rows.length === 0 && (
        <Empty title="No rows for these filters" icon="inbox">Try a wider date range, or clear a filter.</Empty>
      )}

      {previewed && rows.length > 0 && (
        <>
          {pmTotals && <div className="stats report-totals mt"><Stat label="Planned in range" value={fmtMinutes(pmTotals.planned)} icon="calendar"/><Stat label="Approved in range" value={fmtMinutes(pmTotals.approved)} icon="check"/><Stat label="Awaiting approval" value={fmtMinutes(pmTotals.pending)} icon="hourglass"/><Stat label="Draft / changes" value={fmtMinutes(pmTotals.draft)} icon="clock"/><Stat label="Approved minus plan" value={signedEffort(pmTotals.approved-pmTotals.planned,fmtMinutes)} sub="Same selected dates" icon="chart"/></div>}
          <p className="muted sm" style={{ marginTop: 12 }}>
            {rows.length.toLocaleString()} row{rows.length === 1 ? '' : 's'}
            {rows.length > PREVIEW_ROWS && <> · showing the first {PREVIEW_ROWS}</>} · the download uses the last previewed filters. Preview again after changing them.
          </p>
          {pmTotals && <TableScroll label="Project effort summary">
            <table className="compact mobile-records pm-report-table" role="table">
              <thead role="rowgroup"><tr role="row"><th scope="col" role="columnheader">Project</th><th scope="col" role="columnheader">Employee</th><th scope="col" role="columnheader">Assignment</th><th scope="col" role="columnheader" className="num">Planned (h)</th><th scope="col" role="columnheader" className="num">Approved (h)</th><th scope="col" role="columnheader" className="num">Pending (h)</th><th scope="col" role="columnheader" className="num">Draft (h)</th><th scope="col" role="columnheader" className="num">Variance (h)</th></tr></thead>
              <tbody role="rowgroup">{(rows.slice(0, PREVIEW_ROWS) as unknown as ProjectEffortRow[]).map((r,i) => <tr key={i} role="row">
                <td role="cell" data-label="Project"><b>{r.code}</b><div className="muted xs">{r.project_name}{r.project_status === 'archived' ? ' · Archived' : ''}</div></td>
                <td role="cell" data-label="Employee"><b>{r.employee_name}</b><div className="muted xs">{r.department}</div></td>
                <td role="cell" data-label="Assignment"><Badge label={r.team_status} tone={r.team_status === 'Assigned' ? 'green' : r.team_status === 'Project manager' ? 'blue' : 'gray'}/></td>
                <td role="cell" data-label="Planned (h)" className="num">{previewValue(i,'planned_minutes')}</td>
                <td role="cell" data-label="Approved (h)" className="num">{previewValue(i,'approved_minutes')}</td>
                <td role="cell" data-label="Pending (h)" className="num">{previewValue(i,'pending_minutes')}</td>
                <td role="cell" data-label="Draft (h)" className="num">{previewValue(i,'draft_minutes')}</td><td role="cell" data-label="Variance (h)" className="num">{previewValue(i,'variance_minutes')}</td>
              </tr>)}</tbody>
            </table>
          </TableScroll>}
          {pmTotals && <details className="pm-disclosure mt report-full-columns"><summary>Show all report columns (dates, status, manager, department) <Icon name="right" size={15}/></summary><ReportFullTable def={def!} body={body}/></details>}
          {!pmTotals && <ReportFullTable def={def!} body={body}/>}
        </>
      )}

      {(profile.role === 'hr' || profile.role === 'chro' || profile.role === 'admin') && <p className="muted xs" style={{ marginTop: 10 }}>
        Need figures for a single person? <Link href="/people">People</Link> shows one employee at a time.
      </p>}
    </Card>
  )
}

function ReportFullTable({def,body}:{def:ReportDef;body:ReturnType<typeof reportRows>}) {
  return <TableScroll label={`${def.title} preview`}>
            <table>
              <thead>
                <tr>{def!.columns.map((c) => <th key={c.key} className={c.align === 'num' ? 'num' : undefined}>{c.label}</th>)}</tr>
              </thead>
              <tbody>
                {body.map((r, i) => (
                  <tr key={i}>
                    {r.map((v, j) => (
                      <td key={def!.columns[j].key} className={def!.columns[j].align === 'num' ? 'num' : undefined}>
                        {v === '' || v === null || v === undefined ? <span className="muted">—</span>
                          : typeof v === 'boolean' ? (v ? 'Yes' : 'No') : String(v)}
                      </td>
                    ))}
                  </tr>
                ))}
              </tbody>
            </table>
          </TableScroll>
}
