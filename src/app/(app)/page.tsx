import Link from 'next/link'
import { Suspense } from 'react'
import { getApprovalCounts, requireContext } from '@/lib/access/auth'
import { Icon } from '@/components/Icon'
import { CardSkeleton, Notice, PageHead } from '@/components/ui'
import { fmtDateLong } from '@/lib/shared/dates'
import { ROLE_LABEL, rolesApprovedBy } from '@/lib/shared/types'
import AdminSection from './_dashboard/AdminSection'
import ManagerSection from './_dashboard/ManagerSection'
import { CeoApprovalsSection, HrSection, LeadershipSection } from './_dashboard/OrgSections'
import Personal from './_dashboard/Personal'
import PmSection from './_dashboard/PmSection'

export const metadata = { title: 'Dashboard' }

function SectionFallback({ title }: { title: string }) {
  return (
    <>
      <h2 className="section-h">{title}</h2>
      <div className="grid g2">
        <CardSkeleton />
        <CardSkeleton />
      </div>
    </>
  )
}

function greeting(tz: string) {
  const h = Number(new Intl.DateTimeFormat('en-GB', { timeZone: tz, hour: 'numeric', hourCycle: 'h23' }).format(new Date()))
  return h < 12 ? 'Good morning' : h < 17 ? 'Good afternoon' : 'Good evening'
}

/**
 * Role-based dashboard. Each section is an async server component that loads only
 * its own data; sections stream in independently (Suspense), so the page shell
 * appears immediately. Confidential details are only shown to roles allowed to see
 * them — org-wide sections use totals from org_overview().
 */
export default async function Dashboard() {
  const ctx = await requireContext()
  const { profile, org, today, isApprover, personal, reports } = ctx
  const role = profile.role
  const first = profile.full_name.split(' ')[0]

  // System Administrator: technical overview only — no personal work, no business approvals.
  if (role === 'admin') {
    return (
      <>
        <PageHead className="dashboard-head" title={`${greeting(org.timezone)}, ${first}`} sub={`${fmtDateLong(today)} · ${ROLE_LABEL[role]} · ${org.org_name}`}><Link className="btn" href="/audit"><Icon name="history" size={15}/> Audit logs</Link><Link className="btn primary" href="/people"><Icon name="users" size={15}/> Manage accounts</Link></PageHead>
        <Suspense fallback={<SectionFallback title="System administration" />}>
          <AdminSection ctx={ctx} />
        </Suspense>
      </>
    )
  }

  const counts = await getApprovalCounts()

  return (
    <>
      <PageHead className="dashboard-head" title={`${greeting(org.timezone)}, ${first}`} sub={`${fmtDateLong(today)} · ${ROLE_LABEL[role]} · ${org.org_name}`}>
        {role === 'pm' && <><Link className="btn" href="/reports"><Icon name="chart" size={15}/> Effort report</Link><Link className="btn primary" href="/projects?new=1"><Icon name="plus" size={15}/> New project</Link></>}
        {(role === 'employee' || role === 'leader') && personal && profile.tracks_time && <Link className={isApprover && counts.total > 0 ? 'btn' : 'btn primary'} href="/timesheet"><Icon name="plus" size={15} /> Log time</Link>}
        {(role === 'employee' || role === 'leader') && personal && <Link className={!profile.tracks_time && !(isApprover && counts.total > 0) ? 'btn primary' : 'btn'} href="/leave?new=1"><Icon name="leave" size={15} /> Request leave</Link>}
        {role === 'manager' && <Link className="btn" href="/capacity"><Icon name="trend" size={15}/> Team capacity</Link>}
        {(role === 'hr' || role === 'chro') && <><Link className="btn" href="/settings"><Icon name="settings" size={15}/> Policies &amp; holidays</Link><Link className={role === 'hr' ? 'btn primary' : 'btn'} href="/reports?report=payroll"><Icon name="download" size={15}/> Payroll reports</Link></>}
        {role === 'ceo' && <Link className={counts.total ? 'btn' : 'btn primary'} href="/insights"><Icon name="chart" size={15}/> Utilisation overview</Link>}
        {/* Every approver (Manager, CHRO, CEO) always gets the same Approvals entry point, whether or not something is waiting. */}
        {isApprover && (
          <Link className={counts.total > 0 ? 'btn primary' : 'btn'} href="/approvals">
            <Icon name="check" size={15} /> {counts.total > 0 ? `Review ${counts.total} approval${counts.total === 1 ? '' : 's'}` : 'Approvals'}
          </Link>
        )}
      </PageHead>
      {isApprover && counts.error && <Notice kind="bad">Your approval counts could not be loaded, so the numbers below may show 0. Open Approvals to see what is waiting.</Notice>}
      {isApprover && reports === 0 && (
        <Notice kind="warn" title="Nobody is assigned to you as their approver yet">
          You have the same approval features as every other {ROLE_LABEL[role]}, but requests only reach the approver assigned to each person, so your queue stays empty until someone is assigned to you. Ask the System Administrator to assign the people who should report to you ({rolesApprovedBy(role).map((r) => ROLE_LABEL[r]).join(', ')}) in People Management → Reporting Hierarchy.
        </Notice>
      )}

      {(role === 'hr' || role === 'chro') && (
        <Suspense fallback={<SectionFallback title={role === 'chro' ? 'HR oversight' : 'HR overview'} />}>
          <HrSection ctx={ctx} counts={role === 'chro' ? counts : null} />
        </Suspense>
      )}
      {role === 'ceo' && (
        <>
          <Suspense fallback={<SectionFallback title="Leadership overview" />}>
            <LeadershipSection ctx={ctx} title="Leadership overview" />
          </Suspense>
          <Suspense fallback={<SectionFallback title="CHRO approvals" />}>
            <CeoApprovalsSection ctx={ctx} counts={counts} />
          </Suspense>
        </>
      )}
      {role === 'pm' && (
        <Suspense fallback={<SectionFallback title="My projects" />}>
          <PmSection ctx={ctx} />
        </Suspense>
      )}
      {role === 'manager' && (
        <Suspense fallback={<SectionFallback title="My team" />}>
          <ManagerSection ctx={ctx} counts={counts} />
        </Suspense>
      )}
      {personal && (!['employee','leader'].includes(role) ? (
        <details className="card pm-disclosure personal-work mt">
          <summary><div><h2>My own time &amp; leave</h2><p className="muted sm">Your timesheet, leave balance and personal activity</p></div><Icon name="right" size={18}/></summary>
          <div className="row mt">{profile.tracks_time && <Link className="btn primary" href="/timesheet">Log time</Link>}<Link href="/leave?new=1" className="btn">Request leave</Link></div>
          <Suspense fallback={<SectionFallback title="My work" />}><Personal ctx={ctx}/></Suspense>
        </details>
      ) : (
        <Suspense fallback={<SectionFallback title="My work" />}>
          <Personal ctx={ctx} />
        </Suspense>
      ))}
    </>
  )
}
