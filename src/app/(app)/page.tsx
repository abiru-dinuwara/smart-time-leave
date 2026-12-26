import { Suspense } from 'react'
import { getApprovalCounts, requireContext } from '@/lib/auth'
import { Icon } from '@/components/Icon'
import { CardSkeleton, Notice, PageHead } from '@/components/ui'
import { fmtDateLong } from '@/lib/dates'
import { ROLE_LABEL, rolesApprovedBy } from '@/lib/types'
import AdminSection from './_dashboard/AdminSection'
import ManagerSection from './_dashboard/ManagerSection'
import { CeoApprovalsSection, HrSection, LeadershipSection, UtilisationSection } from './_dashboard/OrgSections'
import Personal from './_dashboard/Personal'
import PmSection from './_dashboard/PmSection'
import PriorityTasks from './_dashboard/PriorityTasks'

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
        <PageHead className="dashboard-head priority-dashboard-head" title={`${greeting(org.timezone)}, ${first}`} sub={`${fmtDateLong(today)} · ${ROLE_LABEL[role]} · ${org.org_name}`} />
        <PriorityTasks role={role} tracksTime={profile.tracks_time} />
        <Suspense fallback={<SectionFallback title="System administration" />}>
          <AdminSection ctx={ctx} />
        </Suspense>
      </>
    )
  }

  const counts = await getApprovalCounts()

  return (
    <>
      <PageHead className="dashboard-head priority-dashboard-head" title={`${greeting(org.timezone)}, ${first}`} sub={`${fmtDateLong(today)} · ${ROLE_LABEL[role]} · ${org.org_name}`} />
      <PriorityTasks role={role} tracksTime={profile.tracks_time} counts={counts} />
      {isApprover && counts.error && <Notice kind="bad">Your approval counts could not be loaded, so the numbers below may show 0. Open Approvals to see what is waiting.</Notice>}
      {isApprover && reports === 0 && (
        <Notice kind="warn" title="Nobody is assigned to you as their approver yet">
          You have the same approval features as every other {ROLE_LABEL[role]}, but requests only reach the approver assigned to each person, so your queue stays empty until someone is assigned to you. Ask the System Administrator to assign the people who should report to you ({rolesApprovedBy(role).map((r) => ROLE_LABEL[r]).join(', ')}) in People Management → Reporting Hierarchy.
        </Notice>
      )}

      {(role === 'ceo' || role === 'chro') && (
        <Suspense fallback={<SectionFallback title="Workforce utilisation" />}><UtilisationSection ctx={ctx} /></Suspense>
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
      {personal && (role !== 'employee' && role !== 'leader' ? (
        <details className="card pm-disclosure personal-work mt">
          <summary><div><h2>My own time &amp; leave</h2><p className="muted sm">Your timesheet, leave balance and personal activity</p></div><Icon name="right" size={18}/></summary>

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
