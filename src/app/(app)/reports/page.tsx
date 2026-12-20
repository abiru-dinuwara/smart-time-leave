import Link from 'next/link'
import type { ReactNode } from 'react'
import { requireContext } from '@/lib/auth'
import { Notice, PageHead } from '@/components/ui'
import { Icon } from '@/components/Icon'
import { ACTION_GROUPS } from '@/lib/audit'
import { monthToDate, previousMonth } from '@/lib/exports'
import { scopesFor } from '@/lib/capacity'
import { reportsFor } from '@/lib/reports'
import ReportBuilder from './ReportBuilder'
import type { SP } from '@/components/ui'

export const metadata = { title: 'Reports & Exports' }

/**
 * One place for every download the signed-in user may take (update 0015).
 * Each card is a plain GET form to a route under /exports; the database decides
 * which rows are included, so a card only appears when the role can use it.
 */
export default async function ReportsPage({ searchParams }: { searchParams: SP }) {
  const ctx = await requireContext()
  const { profile, today, seesApprovalHistory, isAdmin } = ctx
  const sp = await searchParams
  const available = reportsFor(profile.role)
  const role = profile.role
  const year = Number(today.slice(0, 4))
  const prev = previousMonth(today)
  const mtd = monthToDate(today)
  const hr = role === 'hr' || role === 'chro'
  const projects = role === 'pm' || role === 'hr' || role === 'chro' || role === 'ceo'
  const capacity = scopesFor(role).length > 0

  if (role === 'pm') return <>
    <PageHead title="Reports & Exports" sub="Review your project hours for a date range, then download the same report as CSV or Excel.">
      <Link className="btn" href="/capacity"><Icon name="trend" size={16}/> Capacity forecast</Link>
    </PageHead>
    <ReportBuilder ctx={ctx} reports={available} sp={sp}/>
    <details className="card pm-disclosure"><summary><h2>Quick downloads</h2><Icon name="right" size={16}/></summary>
      <div className="grid g2 mt">
        <ExportCard icon="folder" title="Project effort (CSV)" action="/exports/project-effort" text="All your projects, including archived projects. For one project, use the report above.">
          <DateFld id="pe-from" name="from" label="From" value={mtd.from}/>
          <DateFld id="pe-to" name="to" label="To" value={mtd.to}/>
        </ExportCard>
        <section className="card"><h2 className="mb">Capacity forecast</h2><p className="muted sm mb">Choose a project and dates on Capacity, then download the visible plan or leave forecast as CSV.</p><Link href="/capacity" className="btn primary">Open Capacity</Link></section>
      </div>
    </details>
  </>

  return (
    <>
      <PageHead title="Reports & Exports" sub="Download your data as CSV files that open in Excel, Google Sheets or Numbers. Each file contains only what your role is allowed to see." />
      <Notice kind="info">Files are created when you click <b>Download</b> and are not stored anywhere. Payroll, leave, timesheet and attendance exports are recorded in the audit log.</Notice>

      {available.length > 0 && <ReportBuilder ctx={ctx} reports={available} sp={sp} />}

      {available.length > 0 && <h2 className="section-h">Quick downloads</h2>}

      <div className="grid g2 mb">
        {seesApprovalHistory && (
          <ExportCard icon="history" title="Approval history" action="/exports/approval-history" text={hr ? 'Every leave and timesheet decision in the organisation (read only).' : 'The requests of people assigned to you and every decision you made.'}>
            <DateFld id="ah-from" name="from" label="From" value={prev.from} />
            <DateFld id="ah-to" name="to" label="To" value={mtd.to} />
            <div className="fld">
              <label htmlFor="ah-status">Status</label>
              <select id="ah-status" name="status" defaultValue="">
                <option value="">Any status</option>
                <option value="pending">Pending</option>
                <option value="approved">Approved</option>
                <option value="rejected">Rejected</option>
                <option value="changes">Changes requested</option>
                <option value="cancelled">Cancelled</option>
              </select>
            </div>
            <p className="muted xs" style={{ gridColumn: '1 / -1' }}>More filters: open <Link href="/approvals/history">Approval History</Link>, filter, then use its Download button.</p>
          </ExportCard>
        )}
        {hr && (
          <ExportCard icon="briefcase" title="Payroll summary" action="/exports/payroll" text="Per person: scheduled hours, approved hours, hours awaiting approval, approved leave days by type, and working days with no submitted timesheet.">
            <DateFld id="pr-from" name="from" label="From" value={prev.from} />
            <DateFld id="pr-to" name="to" label="To" value={prev.to} />
            <p className="muted xs" style={{ gridColumn: '1 / -1' }}>Up to 3 months at a time. Default: last month.</p>
          </ExportCard>
        )}
        {hr && (
          <ExportCard icon="leave" title="Leave balances" action="/exports/leave-balances" text="Allowance, used, pending and remaining days for every active employee and leave type.">
            <YearFld id="lb-year" year={year} />
          </ExportCard>
        )}
        {projects && (
          <ExportCard icon="folder" title="Project effort" action="/exports/project-effort" text="Planned vs actual hours on every project, per person.">
            <DateFld id="pe-from" name="from" label="From" value={mtd.from} />
            <DateFld id="pe-to" name="to" label="To" value={mtd.to} />
          </ExportCard>
        )}
        {capacity && (
          <div className="card">
            <div className="ch"><h2 className="row tight"><Icon name="trend" size={18} /> Capacity forecast</h2></div>
            <p className="sm" style={{ marginBottom: 12 }}>Download the selected Capacity Plan or Leave forecast, including its dates and period.</p>
            <Link className="btn primary" href="/capacity"><Icon name="trend" size={15} /> Open Capacity, then Download CSV</Link>
          </div>
        )}
        {isAdmin && (
          <ExportCard icon="history" title="Audit log" action="/exports/audit" text="Who did what and when. Dates are in UTC, as on the Audit Logs page.">
            <div className="fld">
              <label htmlFor="al-group">Action type</label>
              <select id="al-group" name="group" defaultValue="">
                {ACTION_GROUPS.map(([k, l]) => <option key={k} value={k}>{l}</option>)}
              </select>
            </div>
            <DateFld id="al-from" name="from" label="From (UTC)" value={prev.from} />
            <DateFld id="al-to" name="to" label="To (UTC)" value={mtd.to} />
          </ExportCard>
        )}
      </div>
    </>
  )
}

function ExportCard({ icon, title, text, action, children }: { icon: string; title: string; text: string; action: string; children: ReactNode }) {
  return (
    <form className="card" method="get" action={action}>
      <div className="ch"><h2 className="row tight"><Icon name={icon} size={18} /> {title}</h2></div>
      <p className="sm" style={{ marginBottom: 12 }}>{text}</p>
      <div className="filter-grid" style={{ marginBottom: 12 }}>{children}</div>
      <button className="btn primary" type="submit"><Icon name="download" size={15} /> Download CSV</button>
    </form>
  )
}

function DateFld({ id, name, label, value }: { id: string; name: string; label: string; value: string }) {
  return (
    <div className="fld">
      <label htmlFor={id}>{label}</label>
      <input id={id} type="date" name={name} defaultValue={value} required />
    </div>
  )
}

function YearFld({ id, year }: { id: string; year: number }) {
  return (
    <div className="fld">
      <label htmlFor={id}>Year</label>
      <select id={id} name="year" defaultValue={String(year)}>
        {[year + 1, year, year - 1, year - 2].map((y) => <option key={y} value={y}>{y}</option>)}
      </select>
    </div>
  )
}
