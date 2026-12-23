import { requireContext } from '@/lib/auth'
import { approverInfo } from '@/lib/routing'
import { Avatar, Badge, Card, Flash, KV, PageHead, one, type SP } from '@/components/ui'
import ConnectedAccounts from './ConnectedAccounts'
import { ROLE_LONG_LABEL } from '@/lib/types'

export const metadata = { title: 'My Profile' }

/** The signed-in user's own account details (read-only). Accounts are managed by the System Administrator. */
export default async function ProfilePage({ searchParams }: { searchParams: SP }) {
  const ctx = await requireContext()
  const sp = await searchParams
  const { profile, personal } = ctx
  // Only roles with a personal workflow need an approver for their own submissions.
  const approver = personal ? await approverInfo(ctx) : null
  return (
    <>
      <PageHead title="My Profile" sub="Your account details. Role, approver and account status are managed by the System Administrator." />
      <Flash ok={one(sp.ok)} error={one(sp.error)} />
      <Card className="profile-card" title="Account information">
        <div className="row profile-identity">
          <Avatar name={profile.full_name} large />
          <div>
            <h2>{profile.full_name}</h2>
            <div className="muted sm">{profile.email}</div>
            <div className="mt"><Badge label={ROLE_LONG_LABEL[profile.role]} tone="blue" icon={false}/></div>
          </div>
        </div>
        <KV
          items={[
            ['Employee no.', profile.emp_no ?? '—'],
            ['Position', profile.position ?? '—'],
            ['Department', profile.department ?? '—'],
            ['Team', profile.team ?? '—'],
            ['Approver', approver ? approver.approverName ?? 'Not assigned' : 'Not applicable'],
            ['Personal timesheet & leave', personal ? (profile.tracks_time ? 'Timesheet and leave' : 'Leave only (time tracking off)') : 'Not applicable for this role'],
          ]}
        />
      </Card>
      {personal && profile.tracks_time && <ConnectedAccounts ctx={ctx} />}
    </>
  )
}
