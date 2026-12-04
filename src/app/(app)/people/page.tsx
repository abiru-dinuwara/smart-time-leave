import Link from 'next/link'
import { requireRole } from '@/lib/auth'
import { Avatar, Badge, Empty, Flash, KV, Notice, PageHead, one, type SP } from '@/components/ui'
import { Icon } from '@/components/Icon'
import { adminAuthConfigured } from '@/lib/supabase/admin'
import { APP_ROLES, ROLE_LABEL, ROLE_LONG_LABEL, ROUTE_LABEL, isAppRole, roleLabel, routeForRole, type AppRole, type Profile } from '@/lib/types'
import { createUser, updatePerson } from './actions'
import PersonForm from './PersonForm'
import { PROFILE_COLS, PeopleTabs, loadApproverImpact, loadApproverOptions, type RoutingIssue } from './shared'

export const metadata = { title: 'People' }

const roleTone = (r: AppRole) => (r === 'admin' ? 'amber' : r === 'ceo' || r === 'chro' ? 'red' : r === 'employee' ? 'gray' : 'blue')

/**
 * People Management (update 0010).
 *  - System Administrator: search, create accounts, edit details, assign any of the eight
 *    roles (CEO and CHRO included), assign approvers, activate / deactivate.
 *  - HR and the CHRO: read-only directory (no roles, approvers or account status).
 *  - Everyone else (the CEO included): no access.
 */
export default async function PeoplePage({ searchParams }: { searchParams: SP }) {
  const { supabase, profile } = await requireRole('admin', 'hr', 'chro')
  const isAdmin = profile.role === 'admin'
  const sp = await searchParams
  const q = (one(sp.q) ?? '').trim().slice(0, 80)
  const roleFilter = isAppRole(one(sp.role)) ? (one(sp.role) as AppRole) : ''
  const status = one(sp.status) === 'active' || one(sp.status) === 'inactive' ? (one(sp.status) as 'active' | 'inactive') : ''

  let query = supabase.from('profiles').select(PROFILE_COLS).order('active', { ascending: false }).order('full_name').limit(500)
  // strip characters that have meaning in PostgREST filter syntax
  const safe = q.replace(/[,()*%\\:"']/g, ' ').trim()
  if (safe) query = query.or(`full_name.ilike.%${safe}%,email.ilike.%${safe}%`)
  if (roleFilter) query = query.eq('role', roleFilter)
  if (status) query = query.eq('active', status === 'active')

  const [peopleRes, approvers, issuesRes, impact, nameRes, ownedRes] = await Promise.all([
    query,
    loadApproverOptions(supabase),
    supabase.rpc('approval_routing_issues'),
    isAdmin ? loadApproverImpact(supabase) : Promise.resolve(new Map<string, { reports: number; pending: number }>()),
    supabase.from('profiles').select('id, full_name, role'),
    isAdmin ? supabase.from('projects').select('pm_id, code').not('pm_id', 'is', null).order('code') : Promise.resolve({ data: [], error: null }),
  ])
  if ([peopleRes, issuesRes, nameRes, ownedRes].some((r) => r.error)) throw new Error('People Management could not be loaded.')
  const owned = new Map<string, string[]>()
  for (const project of ownedRes.data ?? []) {
    const list = owned.get(project.pm_id) ?? []
    list.push(project.code)
    owned.set(project.pm_id, list)
  }
  const people = (peopleRes.data ?? []) as Profile[]
  const names = new Map(((nameRes.data ?? []) as Pick<Profile, 'id' | 'full_name' | 'role'>[]).map((p) => [p.id, p]))
  const issues = (issuesRes.data ?? []) as RoutingIssue[]
  const noApprover = issues.filter((i) => i.issue === 'no_approver')
  const stuck = issues.filter((i) => i.issue === 'pending_without_approver')
  const filtered = Boolean(q || roleFilter || status)
  const returnTo = '/people'
  const canCreate = isAdmin && adminAuthConfigured()

  return (
    <>
      <PageHead
        title={isAdmin ? 'People Management' : 'People Directory'}
        sub={isAdmin ? 'Create accounts, assign roles and approvers, and activate or deactivate access.' : 'Read-only staff directory. Accounts, roles and approvers are managed by the System Administrator.'}
      />
      <Flash ok={one(sp.ok)} error={one(sp.error)} />
      {isAdmin && <PeopleTabs current="people" />}

      {noApprover.length > 0 && (
        <Notice kind="warn" title={`${noApprover.length} active ${noApprover.length === 1 ? 'person has' : 'people have'} no valid approver`}>
          They cannot submit timesheets or leave until one is assigned{isAdmin ? <> on the <Link href="/people/hierarchy">Reporting Hierarchy</Link> page</> : ''}:{' '}
          {noApprover.map((i) => `${i.full_name} (${i.detail})`).join('; ')}.
        </Notice>
      )}
      {stuck.length > 0 && (
        <Notice kind="warn" title={`${stuck.length} pending request${stuck.length === 1 ? ' has' : 's have'} no valid approver`}>
          Assigning the correct approver moves the request to them automatically: {stuck.map((i) => `${i.full_name} — ${i.detail}`).join('; ')}.
        </Notice>
      )}

      <form className="card filters" method="get" aria-label="Search people">
        <div className="filter-grid">
          <div className="fld">
            <label htmlFor="pq">Search</label>
            <input id="pq" name="q" defaultValue={q} placeholder="Name or email" maxLength={80} />
          </div>
          <div className="fld">
            <label htmlFor="prole">Role</label>
            <select id="prole" name="role" defaultValue={roleFilter}>
              <option value="">All roles</option>
              {APP_ROLES.map((r) => <option key={r} value={r}>{ROLE_LABEL[r]}</option>)}
            </select>
          </div>
          <div className="fld">
            <label htmlFor="pstatus">Status</label>
            <select id="pstatus" name="status" defaultValue={status}>
              <option value="">Active and inactive</option>
              <option value="active">Active</option>
              <option value="inactive">Inactive</option>
            </select>
          </div>
        </div>
        <div className="row">
          <button className="btn primary" type="submit"><Icon name="search" size={15} /> Search</button>
          {filtered && <Link className="btn ghost" href="/people">Clear</Link>}
        </div>
      </form>

      {isAdmin && (
        <section className="card" style={{ marginBottom: 16 }}>
          {canCreate ? (
            <details className="form" open={Boolean(one(sp.error)) && one(sp.create) === '1'}>
              <summary className="btn primary"><Icon name="userplus" size={15} /> Create account</summary>
              <p className="hint-line" style={{ margin: '10px 0' }}>
                Creates a real Supabase Authentication account with the role and approver you choose. Sign-up metadata never sets a role.
              </p>
              <PersonForm mode="create" approvers={approvers} action={createUser} returnTo="/people?create=1" />
            </details>
          ) : (
            <Notice title="Adding someone new">
              In-app account creation is switched off on this server (no server-only <code>SUPABASE_SERVICE_ROLE_KEY</code>). Create the account in
              Supabase → Authentication → Users → Add user; it appears below as an Employee, then assign its role and approver here.
            </Notice>
          )}
        </section>
      )}

      <p className="muted sm" style={{ margin: '0 0 8px' }}>{people.length} account{people.length === 1 ? '' : 's'}{filtered ? ' match' : ''}{people.length === 500 ? ' (first 500 shown — refine the search)' : ''}</p>
      {people.length === 0 ? (
        <section className="card"><Empty title="No accounts found" icon="users">Try a different search or filter.</Empty></section>
      ) : (
        people.map((p) => {
          const route = routeForRole(p.role)
          const approver = p.manager_id ? names.get(p.manager_id) : undefined
          const validApprover = Boolean(route && approver && approver.role === route)
          return (
            <div className="card" key={p.id} style={{ marginBottom: 12 }}>
              <details className="form">
                <summary>
                  <div className="row between">
                    <div className="row">
                      <Avatar name={p.full_name} />
                      <div>
                        <b>{p.full_name}</b> {p.id === profile.id && <span className="muted sm">(you)</span>}
                        <div className="muted sm">
                          {p.email} · {p.position ?? 'No position'}{p.department ? ` · ${p.department}` : ''}
                          {route
                            ? ` · approver: ${approver ? `${approver.full_name} (${roleLabel(approver.role)})${validApprover ? '' : ' — invalid'}` : `no ${ROUTE_LABEL[route]} assigned`}`
                            : ' · no approver (not applicable)'}
                        </div>
                      </div>
                    </div>
                    <div className="row">
                      <Badge label={roleLabel(p.role)} tone={roleTone(p.role)} />
                      {route && !validApprover && p.active && <Badge label="No valid approver" tone="amber" />}
                      {!p.active && <Badge label="Deactivated" tone="red" />}
                    </div>
                  </div>
                </summary>
                {!isAdmin ? (
                  <div style={{ marginTop: 10 }}>
                    <KV
                      items={[
                        ['Role', ROLE_LONG_LABEL[p.role]],
                        ['Employee no.', p.emp_no ?? '—'],
                        ['Team', p.team ?? '—'],
                        ['Tracks time', p.tracks_time ? 'Yes' : 'No'],
                        ['Status', p.active ? 'Active' : 'Deactivated'],
                      ]}
                    />
                  </div>
                ) : p.id === profile.id ? (
                  <form action={updatePerson} style={{ marginTop: 10 }}>
                    <input type="hidden" name="id" value={p.id} />
                    <input type="hidden" name="return_to" value={returnTo} />
                    <p className="muted sm">You can change your own name only. Your role and account status can be changed by another System Administrator.</p>
                    <div className="frow">
                      <div className="fld"><label htmlFor={`self-${p.id}`}>Full name</label><input id={`self-${p.id}`} name="full_name" defaultValue={p.full_name} required maxLength={120} /></div>
                    </div>
                    <button className="btn primary" type="submit">Save</button>
                  </form>
                ) : (
                  <div style={{ marginTop: 10 }}>
                    <PersonForm mode="edit" person={p} approvers={approvers} impact={impact.get(p.id)} ownedProjects={owned.get(p.id)} action={updatePerson} returnTo={returnTo} />
                  </div>
                )}
              </details>
            </div>
          )
        })
      )}
    </>
  )
}
