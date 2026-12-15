import Link from 'next/link'
import type { ReactNode } from 'react'
import { requireContext } from '@/lib/auth'
import { Notice, PageHead } from '@/components/ui'
import { Icon } from '@/components/Icon'
import { ACTION_GROUPS } from '@/lib/audit'
import { monthToDate, previousMonth } from '@/lib/exports'
import { scopesFor } from '@/lib/capacity'

export const metadata = { title: 'Reports & Exports' }

/**
 * One place for every download the signed-in user may take (update 0015).
 * Each card is a plain GET form to a route under /exports; the database decides
 * which rows are included, so a card only appears when the role can use it.
 */
export default async function ReportsPage() {
  const { profile, today, personal, seesApprovalHistory, isAdmin } = await requireContext()
  const role = profile.role
  const year = Number(today.slice(0, 4))
  const prev = previousMonth(today)
  const mtd = monthToDate(today)
  const hr = role === 'hr' || role === 'chro'
  const projects = role === 'pm' || role === 'hr' || role === 'chro' || role === 'ceo'
  const capacity = scopesFor(role).length > 0

  return (
    <>
      <PageHead title="Reports & Exports" sub="Download your data as CSV files that open in Excel, Google Sheets or Numbers. Each file contains only what your role is allowed to see." />
      <Notice kind="info">Files are created when you click <b>Download</b> and are not stored anywhere. Payroll and leave balance exports are recorded in the audit log.</Notice>

      <div className="grid g2 mb">
        {personal && profile.tracks_time && (
          <ExportCard icon="clock" title="My timesheet" action="/exports/my-timesheet" text="Every time entry with project, task, times, break, hours, day status and your approver's comment.">
            <DateFld id="mt-from" name="from" label="From" value={mtd.from} />
            <DateFld id="mt-to" name="to" label="To" value={mtd.to} />
          </ExportCard>
        )}
        {personal && (
          <ExportCard icon="leave" title="My leave" action="/exports/my-leave" text="Your leave requests in a year: type, dates, working days, status, who decided and their comment.">
            <YearFld id="ml-year" year={year} />
          </ExportCard>
        )}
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
          <ExportCard icon="folder" title="Project effort" action="/exports/project-effort" text={role === 'pm' ? 'Planned vs actual hours on your projects, per person: approved, awaiting approval and not yet submitted.' : 'Planned vs actual hours on every project, per person.'}>
            <DateFld id="pe-from" name="from" label="From" value={mtd.from} />
            <DateFld id="pe-to" name="to" label="To" value={mtd.to} />
          </ExportCard>
        )}
        {capacity && (
          <div className="card">
            <div className="ch"><h2 className="row tight"><Icon name="trend" size={18} /> Capacity forecast</h2></div>
            <p className="sm" style={{ marginBottom: 12 }}>Scheduled hours, approved and pending leave, and available hours per person per week.</p>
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
