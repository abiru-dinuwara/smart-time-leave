import { requireAdmin } from '@/lib/access/auth'
import { Avatar, Badge, Card, Empty, Flash, Notice, PageHead, one, type SP } from '@/components/ui'
import { ROLE_LABEL, ROUTE_LABEL, roleLabel, routeForRole, type Profile } from '@/lib/shared/types'
import { assignApprover } from '../actions'
import { PROFILE_COLS, PeopleTabs, byName, loadApproverImpact, type RoutingIssue } from '../shared'

export const metadata = { title: 'Reporting Hierarchy' }

/**
 * Reporting Hierarchy (System Administrator). Every person's assigned approver in
 * profiles.manager_id, grouped by approver, with a quick reassignment control. The
 * database validates every assignment (right role, active, not self, no cycles) and
 * re-routes waiting requests to the new approver at once.
 */
export default async function HierarchyPage({ searchParams }: { searchParams: SP }) {
  const { supabase } = await requireAdmin()
  const sp = await searchParams
  const [{ data }, issuesRes, impact] = await Promise.all([
    supabase.from('profiles').select(PROFILE_COLS).eq('active', true).order('full_name'),
    supabase.rpc('approval_routing_issues'),
    loadApproverImpact(supabase),
  ])
  const people = (data ?? []) as Profile[]
  const byId = new Map(people.map((p) => [p.id, p]))
  const issues = (issuesRes.data ?? []) as RoutingIssue[]
  const stuck = issues.filter((i) => i.issue === 'pending_without_approver')
  const approvers = people.filter((p) => p.role === 'manager' || p.role === 'chro' || p.role === 'ceo')
  const withRoute = people.filter((p) => routeForRole(p.role) !== null)
  const valid = (p: Profile) => {
    const a = p.manager_id ? byId.get(p.manager_id) : undefined
    return Boolean(a && a.role === routeForRole(p.role))
  }
  const unassigned = withRoute.filter((p) => !valid(p)).sort(byName)
  const returnTo = '/people/hierarchy'

  const reassign = (p: Profile) => {
    const route = routeForRole(p.role)
    if (!route) return null
    const options = approvers.filter((a) => a.role === route && a.id !== p.id)
    return (
      <form action={assignApprover} className="inline-form hierarchy-assignment">
        <input type="hidden" name="id" value={p.id} />
        <input type="hidden" name="return_to" value={returnTo} />
        <label className="sr" htmlFor={`ra-${p.id}`}>Assigned {ROUTE_LABEL[route]} for {p.full_name}</label>
        <select id={`ra-${p.id}`} name="manager_id" defaultValue={valid(p) ? p.manager_id ?? '' : ''}>
          <option value="">— no {ROUTE_LABEL[route]} —</option>
          {options.map((o) => <option key={o.id} value={o.id}>{o.full_name}</option>)}
        </select>
        <button className="btn s" type="submit">Assign</button>
      </form>
    )
  }

  const Row = ({ p }: { p: Profile }) => (
    <li className="li">
      <Avatar name={p.full_name} />
      <div className="grow">
        <div className="t sm">{p.full_name}</div>
        <div className="muted xs">{roleLabel(p.role)}{p.department ? ` · ${p.department}` : ''}</div>
      </div>
      {reassign(p)}
    </li>
  )

  return (
    <>
      <PageHead title="Reporting Hierarchy" sub="Who approves whose timesheets, leave and cancellations. Only the System Administrator changes these assignments." />
      <Flash ok={one(sp.ok)} error={one(sp.error)} />
      <PeopleTabs current="hierarchy" />

      <Notice title="Assignment rules">
        <b>Employee, Team Leader, Project Manager</b> → an active <b>Manager</b>. <b>Manager, HR</b> → an active <b>CHRO</b>.{' '}
        <b>CHRO</b> → an active <b>CEO</b>. <b>CEO</b> and <b>System Administrator</b> → no approver. Nobody approves themselves, and there are
        no fallbacks, delegations or escalations. Changing an approver moves that person&apos;s waiting requests to the new approver; the former
        approver loses authority immediately.
      </Notice>
      {stuck.length > 0 && (
        <Notice kind="warn" title={`${stuck.length} pending request${stuck.length === 1 ? '' : 's'} need a reporting correction`}>
          {stuck.map((i) => `${i.full_name} — ${i.detail}`).join('; ')}.
        </Notice>
      )}

      <Card title={`Without a valid approver (${unassigned.length})`} className="mb">
        {unassigned.length === 0 ? (
          <p className="muted sm">Everyone who needs an approver has a valid one.</p>
        ) : (
          <ul className="list">{unassigned.map((p) => <Row key={p.id} p={p} />)}</ul>
        )}
      </Card>

      {approvers.length === 0 ? (
        <section className="card"><Empty title="No approvers yet" icon="users">Assign the CEO, CHRO and Manager roles on the People Management page first.</Empty></section>
      ) : (
        <div className="grid g2">
          {['ceo', 'chro', 'manager'].flatMap((level) =>
            approvers.filter((a) => a.role === level).sort(byName).map((a) => {
              const reports = people.filter((p) => p.manager_id === a.id && valid(p)).sort(byName)
              const imp = impact.get(a.id)
              return (
                <Card
                  key={a.id}
                  title={<h2>{a.full_name} <span className="muted sm">· {ROLE_LABEL[a.role]}</span></h2>}
                  action={imp?.pending ? <Badge label={`${imp.pending} waiting`} tone="amber" /> : undefined}
                >
                  {reports.length === 0 ? (
                    <p className="muted sm">Nobody is assigned to {a.full_name}.</p>
                  ) : (
                    <ul className="list">{reports.map((p) => <Row key={p.id} p={p} />)}</ul>
                  )}
                </Card>
              )
            }),
          )}
        </div>
      )}
    </>
  )
}
