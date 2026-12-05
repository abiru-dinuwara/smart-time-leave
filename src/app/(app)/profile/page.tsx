import { requireContext } from '@/lib/auth'
import { approverInfo } from '@/lib/routing'
import { Avatar, Card, KV, PageHead } from '@/components/ui'
import { ROLE_LONG_LABEL } from '@/lib/types'

export const metadata = { title: 'My Profile' }

/** The signed-in user's own account details (read-only). Accounts are managed by the System Administrator. */
export default async function ProfilePage() {
  const ctx = await requireContext()
  const { profile, personal } = ctx
  const approver = personal ? await approverInfo(ctx) : null
  return (
    <>
      <PageHead title="My Profile" sub="Your account details. Role, approver and account status are managed by the System Administrator." />
      <Card className="profile-card">
        <div className="row profile-identity">
          <Avatar name={profile.full_name} large />
          <div>
            <h2>{profile.full_name}</h2>
            <div className="muted sm">{profile.email}</div>
          </div>
        </div>
        <KV
          items={[
            ['Role', ROLE_LONG_LABEL[profile.role]],
            ['Employee no.', profile.emp_no ?? '—'],
            ['Position', profile.position ?? '—'],
            ['Department', profile.department ?? '—'],
            ['Team', profile.team ?? '—'],
            ['Approver', approver ? approver.approverName ?? 'Not assigned' : 'Not applicable'],
            ['Personal timesheet & leave', personal ? (profile.tracks_time ? 'Timesheet and leave' : 'Leave only (time tracking off)') : 'Not applicable for this role'],
          ]}
        />
      </Card>
    </>
  )
}
