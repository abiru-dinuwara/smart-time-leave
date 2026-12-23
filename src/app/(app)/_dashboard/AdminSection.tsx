import Link from 'next/link'
import type { AppContext } from '@/lib/auth'
import { TableScroll, Card, Empty, Notice, Stat } from '@/components/ui'
import { Icon } from '@/components/Icon'
import { fmtDateTime } from '@/lib/dates'
import { APP_ROLES, ROLE_LONG_LABEL, type AppRole } from '@/lib/types'

type Issue = { issue: 'no_approver' | 'pending_without_approver'; full_name: string; detail: string }

/**
 * System Administrator dashboard (update 0010). Every number comes from the database:
 * accounts (profiles), routing problems (approval_routing_issues — CEO and System
 * Administrator accounts never need an approver, so they are never listed), and the
 * latest audit entries. No personal timesheet / leave, no business approvals.
 */
export default async function AdminSection({ ctx }: { ctx: AppContext }) {
  const { supabase, org } = ctx
  const [peopleRes, issuesRes, auditRes] = await Promise.all([
    supabase.from('profiles').select('role, active'),
    supabase.rpc('approval_routing_issues'),
    supabase.from('audit_logs').select('id, at, actor_name, action, detail').order('at', { ascending: false }).order('id', { ascending: false }).limit(8),
  ])
  if (peopleRes.error) return <Notice kind="bad">Accounts could not be loaded: {peopleRes.error.message}</Notice>
  const people = (peopleRes.data ?? []) as { role: AppRole; active: boolean }[]
  const issues = (issuesRes.data ?? []) as Issue[]
  const audit = (auditRes.data ?? []) as { id: number; at: string; actor_name: string | null; action: string; detail: string }[]

  const total = people.length
  const active = people.filter((p) => p.active).length
  // An active account with no approver and an already-pending request with no approver need different follow-up.
  const noApprover = issues.filter((i) => i.issue === 'no_approver')
  const stuck = issues.filter((i) => i.issue === 'pending_without_approver')
  const byRole = (r: AppRole) => people.filter((p) => p.role === r)

  return (
    <section className="dashboard-section" aria-labelledby="system-administration">
      <h2 className="section-h" id="system-administration">System administration</h2>
      <div className="stats">
        <Stat label="User accounts" value={total} sub={`${active} active · ${total - active} inactive`} icon="users" href="/people" />
        <Stat label="Active accounts" value={active} icon="idcard" href="/people?status=active" />
        <Stat label="Inactive accounts" value={total - active} icon="userminus" href="/people?status=inactive" />
        <Stat
          label="Without a valid approver"
          value={noApprover.length}
          tone={noApprover.length ? 'warn' : undefined}
          sub="active people who cannot submit requests"
          icon="alert"
          href="/people/hierarchy"
        />
        <Stat
          label="Requests needing a reporting fix"
          value={stuck.length}
          tone={stuck.length ? 'warn' : undefined}
          sub="waiting with nobody authorised to decide"
          icon="hourglass"
          href="/people/hierarchy"
        />
      </div>

      <div className="grid g2" style={{ marginBottom: 16 }}>
        <Card title="Accounts by role" flush action={<Link className="btn s ghost" href="/people/roles">Roles &amp; Permissions</Link>}>
          <TableScroll label="Accounts by role">
            <table>
              <thead><tr><th scope="col">Role</th><th scope="col" className="num">Active</th><th scope="col" className="num">Inactive</th></tr></thead>
              <tbody>
                {APP_ROLES.map((r) => {
                  const rows = byRole(r)
                  const a = rows.filter((p) => p.active).length
                  return (
                    <tr key={r}>
                      <td><Link href={`/people?role=${r}`}>{ROLE_LONG_LABEL[r]}</Link></td>
                      <td className="num">{a}</td>
                      <td className="num">{rows.length - a}</td>
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </TableScroll>
        </Card>

        <Card title="Reporting issues" action={<Link className="btn s ghost" href="/people/hierarchy">Reporting Hierarchy</Link>}>
          {issues.length === 0 ? (
            <Empty title="No reporting issues" icon="check">Everyone who needs an approver has a valid one.</Empty>
          ) : (
            <ul className="list">
              {issues.slice(0, 8).map((i, n) => (
                <li className="li" key={n}>
                  <div className="grow">
                    <div className="t sm">{i.full_name}</div>
                    <div className="muted xs">{i.detail}</div>
                  </div>
                </li>
              ))}
              {issues.length > 8 && <li className="li muted sm">…and {issues.length - 8} more</li>}
            </ul>
          )}
        </Card>
      </div>

      <Card title="Recent system activity" flush className="mb" action={<Link className="btn s ghost" href="/audit">All audit logs</Link>}>
        {audit.length === 0 ? (
          <Empty title="Nothing recorded yet" icon="history" />
        ) : (
          <TableScroll label="Recent system activity">
            <table>
              <thead><tr><th scope="col">When</th><th scope="col">Who</th><th scope="col">Action</th><th scope="col">Details</th></tr></thead>
              <tbody>
                {audit.map((l) => (
                  <tr key={l.id}>
                    <td className="nowrap sm">{fmtDateTime(l.at, org.timezone)}</td>
                    <td className="sm">{l.actor_name ?? 'System'}</td>
                    <td className="sm"><b>{l.action}</b></td>
                    <td className="muted sm cell-wide">{l.detail}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableScroll>
        )}
      </Card>

      <h2 className="section-h">Quick access</h2>
      <div className="grid g2">
        <Link className="card" href="/people"><b><Icon name="idcard" size={16} /> People Management</b><div className="muted sm">Create accounts, edit details, activate or deactivate.</div></Link>
        <Link className="card" href="/people/hierarchy"><b><Icon name="users" size={16} /> Roles &amp; Reporting Assignments</b><div className="muted sm">Assign roles and approvers; fix routing issues.</div></Link>
        <Link className="card" href="/settings"><b><Icon name="settings" size={16} /> System Settings</b><div className="muted sm">Organisation, time zone, email domain, working week, back-dating.</div></Link>
        <Link className="card" href="/audit"><b><Icon name="history" size={16} /> Audit Logs</b><div className="muted sm">Read-only record of administrative and workflow events.</div></Link>
      </div>
    </section>
  )
}
