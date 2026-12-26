import Link from 'next/link'
import { requireAdmin } from '@/lib/auth'
import { TableScroll, Card, Flash, Notice, PageHead, one, type SP } from '@/components/ui'
import { APP_ROLES, ROLE_LABEL, ROLE_LONG_LABEL, type AppRole } from '@/lib/types'
import { PeopleTabs } from '../shared'

export const metadata = { title: 'Roles & Permissions' }

/**
 * The fixed permission matrix (update 0010). Enforced by the database; shown here for reference.
 * Every row matches the menu (src/lib/nav.ts) and the page guards, so two people with the
 * same role always get the same features. What differs between them is only their data:
 * who is assigned to them as approver, and whether time tracking is on for them.
 */
const ALL: AppRole[] = ['employee', 'leader', 'pm', 'manager', 'hr', 'chro', 'ceo', 'admin']
const MATRIX: [string, AppRole[]][] = [
  ['Dashboard, notifications, own profile', ALL],
  ['Personal timesheet (when time tracking is on for the person)', ['employee', 'leader', 'pm', 'manager', 'hr', 'chro']],
  ['Personal leave', ['employee', 'leader', 'pm', 'manager', 'hr', 'chro']],
  ['Approvals queue (only people assigned to them)', ['manager', 'chro', 'ceo']],
  ['Approves Employees, Team Leaders, PMs (assigned)', ['manager']],
  ['Approves Managers and HR (assigned)', ['chro']],
  ['Approves the CHRO (assigned)', ['ceo']],
  ['Approval history (own queue and decisions)', ['manager', 'ceo']],
  ['Approval history (organisation-wide, read-only)', ['hr', 'chro']],
  ['Team availability (people assigned to them)', ['manager']],
  ['Employee overview (everyone)', ['hr', 'chro']],
  ['Projects: create and manage own projects', ['pm']],
  ['Own projects: team membership, allocations, milestones and Jira mapping', ['pm']],
  ['Own projects: next-week availability', ['pm']],
  ['Projects: aggregate summaries only', ['ceo']],
  ['People directory (read-only)', ['hr', 'chro']],
  ['Leave policies, holidays, employee schedules', ['hr', 'chro']],
  ['Executive organisation overview', ['ceo']],
  ['Team Week: review and approve a week together (assigned people)', ['manager', 'chro', 'ceo']],
  ['Capacity forecast (assigned reporting team only)', ['manager', 'chro']],
  ['Reports & Exports (own scope)', ['pm','manager','hr','chro','ceo']],
  ['Workforce utilisation (aggregate)', ['chro','ceo']],
  ['Project effort by person (own projects)', ['pm']],
  ['Executive project effort (aggregate)', ['ceo']],
  ['Payroll and leave balance exports', ['hr', 'chro']],
  ['Reminder settings', ['admin']],
  ['Account creation', ['admin']],
  ['Role assignment (all eight roles)', ['admin']],
  ['Reporting assignments', ['admin']],
  ['Account activation', ['admin']],
  ['Technical settings', ['admin']],
  ['System audit logs & CSV export', ['admin']],
  ['Approve own request', []],
]

const APPROVER: Record<AppRole, string> = {
  employee: 'Assigned Manager',
  leader: 'Assigned Manager',
  pm: 'Assigned Manager',
  manager: 'Assigned CHRO',
  hr: 'Assigned CHRO',
  chro: 'Assigned CEO',
  ceo: 'Not applicable',
  admin: 'Not applicable',
}

export default async function RolesPage({ searchParams }: { searchParams: SP }) {
  const { supabase } = await requireAdmin()
  const sp = await searchParams
  const { data } = await supabase.from('profiles').select('role, active')
  const rows = (data ?? []) as { role: AppRole; active: boolean }[]
  const count = (r: AppRole, active: boolean) => rows.filter((x) => x.role === r && x.active === active).length

  return (
    <>
      <PageHead title="Roles & Permissions" sub="The eight fixed application roles. Assign them to people on the People Management page." />
      <Flash ok={one(sp.ok)} error={one(sp.error)} />
      <PeopleTabs current="roles" />
      <Notice>
        Roles are fixed: they cannot be renamed, created or deleted, and their permissions are enforced by the database. The System Administrator
        manages accounts and settings but has <b>no business approval authority</b> and is never anyone&apos;s approver.
      </Notice>

      <Card title="Roles in use" flush className="mb">
        <TableScroll label="Roles in use">
          <table>
            <thead><tr><th scope="col">Role</th><th scope="col">Requests approved by</th><th scope="col" className="num">Active</th><th scope="col" className="num">Inactive</th><th scope="col"><span className="sr">People</span></th></tr></thead>
            <tbody>
              {APP_ROLES.map((r) => (
                <tr key={r}>
                  <td><b>{ROLE_LONG_LABEL[r]}</b> <span className="muted xs">({r})</span></td>
                  <td className="sm">{APPROVER[r]}</td>
                  <td className="num">{count(r, true)}</td>
                  <td className="num">{count(r, false)}</td>
                  <td className="right"><Link className="btn s ghost" href={`/people?role=${r}`}>View people</Link></td>
                </tr>
              ))}
            </tbody>
          </table>
        </TableScroll>
      </Card>

      <Card title="Permission matrix" flush>
        <TableScroll label="Permission matrix">
          <table>
            <thead>
              <tr>
                <th scope="col">Permission</th>
                {APP_ROLES.map((r) => <th scope="col" key={r} className="center sm">{ROLE_LABEL[r]}</th>)}
              </tr>
            </thead>
            <tbody>
              {MATRIX.map(([label, roles]) => (
                <tr key={label}>
                  <td className="sm">{label}</td>
                  {APP_ROLES.map((r) => (
                    <td key={r} className="center" aria-label={`${ROLE_LABEL[r]}: ${roles.includes(r) ? 'yes' : 'no'}`}>
                      {roles.includes(r) ? <b>Yes</b> : <span className="muted">No</span>}
                    </td>
                  ))}
                </tr>
              ))}
            </tbody>
          </table>
        </TableScroll>
      </Card>
    </>
  )
}
