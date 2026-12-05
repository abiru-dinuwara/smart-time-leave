import Link from 'next/link'
import { requireAdmin } from '@/lib/auth'
import { TableScroll, Empty, PageHead, Pager, one, type SP } from '@/components/ui'
import { Icon } from '@/components/Icon'
import { fmtDateTime, isIsoDate } from '@/lib/dates'

export const metadata = { title: 'Audit Logs' }

const PAGE_SIZE = 50

/** Common action groups for the filter (prefix match on the recorded action). */
const ACTION_GROUPS: [string, string][] = [
  ['', 'All actions'],
  ['account', 'Accounts & roles'],
  ['reporting', 'Reporting approvers'],
  ['settings', 'System settings'],
  ['leave', 'Leave'],
  ['timesheet', 'Timesheets'],
  ['project', 'Projects'],
]
const GROUP_FILTER: Record<string, string> = {
  account: 'action.ilike.User account%,action.ilike.Account %,action.ilike.%role assigned,action.eq.Role changed,action.ilike.Role provisioned,action.ilike.System Administrator provisioned,action.ilike.Time tracking changed',
  reporting: 'action.eq.Reporting approver changed,action.ilike.Pending requests%',
  settings: 'action.eq.System settings changed,action.eq.Organisation settings changed,action.ilike.Sign-up domain%',
  leave: 'action.ilike.Leave%',
  timesheet: 'action.ilike.Timesheet%',
  project: 'action.ilike.Project%',
}

/**
 * System audit log (System Administrator only, update 0010). Read-only: nobody can edit
 * or delete entries (no table privilege, plus an immutability trigger). Bounded, paged view.
 */
export default async function AuditPage({ searchParams }: { searchParams: SP }) {
  const { supabase, org } = await requireAdmin()
  const sp = await searchParams
  const q = (one(sp.q) ?? '').trim().slice(0, 80)
  const group = Object.hasOwn(GROUP_FILTER, one(sp.group) ?? '') ? (one(sp.group) as string) : ''
  const from = isIsoDate(one(sp.from) ?? '') ? (one(sp.from) as string) : ''
  const to = isIsoDate(one(sp.to) ?? '') ? (one(sp.to) as string) : ''
  const page = Math.max(1, Number.parseInt(one(sp.page) ?? '', 10) || 1)

  let query = supabase
    .from('audit_logs')
    .select('id, at, actor_name, action, detail', { count: 'exact' })
    .order('at', { ascending: false })
    .order('id', { ascending: false })
    .range((page - 1) * PAGE_SIZE, page * PAGE_SIZE - 1)
  const safe = q.replace(/[,()*%\\:"']/g, ' ').trim()
  if (safe) query = query.or(`action.ilike.%${safe}%,detail.ilike.%${safe}%,actor_name.ilike.%${safe}%`)
  if (group) query = query.or(GROUP_FILTER[group])
  if (from) query = query.gte('at', `${from}T00:00:00Z`)
  if (to) query = query.lt('at', `${to}T23:59:59.999Z`)
  const { data, count, error } = await query
  const logs = (data ?? []) as { id: number; at: string; actor_name: string | null; action: string; detail: string }[]
  const filtered = Boolean(q || group || from || to)

  const href = (p: number) => {
    const u = new URLSearchParams()
    if (q) u.set('q', q)
    if (group) u.set('group', group)
    if (from) u.set('from', from)
    if (to) u.set('to', to)
    if (p > 1) u.set('page', String(p))
    const s = u.toString()
    return s ? `/audit?${s}` : '/audit'
  }

  return (
    <>
      <PageHead title="Audit Logs" sub="A permanent, chronological record of who did what. Nobody — including administrators — can edit or delete these entries." />
      <form className="card filters" method="get" aria-label="Filter audit log">
        <div className="filter-grid">
          <div className="fld">
            <label htmlFor="aq">Search</label>
            <input id="aq" name="q" defaultValue={q} placeholder="Actor, action or detail" maxLength={80} />
          </div>
          <div className="fld">
            <label htmlFor="ag">Action type</label>
            <select id="ag" name="group" defaultValue={group}>
              {ACTION_GROUPS.map(([k, l]) => <option key={k} value={k}>{l}</option>)}
            </select>
          </div>
          <div className="fld">
            <label htmlFor="af">From (UTC)</label>
            <input id="af" type="date" name="from" defaultValue={from} />
          </div>
          <div className="fld">
            <label htmlFor="at">To (UTC)</label>
            <input id="at" type="date" name="to" defaultValue={to} />
          </div>
        </div>
        <div className="row">
          <button className="btn primary" type="submit"><Icon name="filter" size={15} /> Apply</button>
          {filtered && <Link className="btn ghost" href="/audit">Clear</Link>}
        </div>
      </form>

      <section className="card flush">
        <div className="ch">
          <h2>Entries</h2>
          <span className="muted sm">{count ?? 0} entr{count === 1 ? 'y' : 'ies'}</span>
        </div>
        {error ? (
          <Empty title="The audit log could not be loaded">{error.message}</Empty>
        ) : logs.length === 0 ? (
          <Empty title={filtered ? 'No matching entries' : 'Nothing recorded yet'} icon="history" />
        ) : (
          <TableScroll label="Audit log entries">
            <table>
              <thead><tr><th scope="col">When</th><th scope="col">Who</th><th scope="col">Action</th><th scope="col">Details</th></tr></thead>
              <tbody>
                {logs.map((l) => (
                  <tr key={l.id}>
                    <td className="nowrap sm">{fmtDateTime(l.at, org.timezone)}</td>
                    <td className="sm">{l.actor_name ?? 'System'}</td>
                    <td><b>{l.action}</b></td>
                    <td className="muted sm cell-wide">{l.detail}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableScroll>
        )}
        <Pager page={page} pageSize={PAGE_SIZE} total={count ?? 0} hrefFor={href} />
      </section>
    </>
  )
}
