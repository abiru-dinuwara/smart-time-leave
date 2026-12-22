import Link from 'next/link'
import type { AppContext } from '@/lib/access/auth'
import { TableScroll, Badge, Empty, Pager } from '@/components/ui'
import { Icon } from '@/components/Icon'
import AddToCalendar from './AddToCalendar'
import { fmtDate, fmtDateTime, n1 } from '@/lib/shared/dates'
import { LEAVE_LABEL, LEAVE_STATUS_LABEL, roleLabel, waitingLabel, type StoredRole, type LeaveRequest, type LeaveStatus, type LeaveType } from '@/lib/shared/types'
import { leaveSyncState, LEAVE_SYNC_TEXT, type ConnectionState, type LeaveSyncRow } from '@/lib/integrations/google/leave-calendar'
import { runLeaveCalendarSync } from '@/lib/integrations/google/runtime'
import SubmitButton from '@/components/SubmitButton'
import { retryLeaveCalendarSync } from './actions'

const PAGE_SIZE = 20
const STATUSES: LeaveStatus[] = ['pending', 'approved', 'rejected', 'changes', 'cancelled', 'draft']

type Req = Pick<
  LeaveRequest,
  'id' | 'type' | 'start_date' | 'end_date' | 'half' | 'days' | 'reason' | 'status' | 'decided_at' | 'decision_note' | 'approval_route' | 'submitted_at' | 'last_submitted_at' | 'created_at'
> & { decider: { full_name: string } | null }
type Hist = { id: string; leave_id: string; action: string; note: string; created_at: string; actor_role: StoredRole | null; actor: { full_name: string } | null }

/** The logged-in user's OWN leave history (any role). Filtered to user_id = me and by row-level security. */
export default async function LeaveHistory({
  ctx,
  sp,
}: {
  ctx: Pick<AppContext, 'supabase' | 'profile' | 'org' | 'today'>
  sp: Record<string, string | string[] | undefined>
}) {
  const { supabase, profile, org, today } = ctx
  const get = (k: string) => (Array.isArray(sp[k]) ? sp[k]?.[0] : (sp[k] as string | undefined)) ?? ''
  const status = STATUSES.includes(get('status') as LeaveStatus) ? (get('status') as LeaveStatus) : ''
  const type = Object.hasOwn(LEAVE_LABEL, get('type')) ? (get('type') as LeaveType) : ''
  const yearNow = Number(today.slice(0, 4))
  const year = /^\d{4}$/.test(get('year')) ? Number(get('year')) : 0
  const page = Math.max(1, Number.parseInt(get('page'), 10) || 1)

  let q = supabase
    .from('leave_requests')
    .select('id, type, start_date, end_date, half, days, reason, status, decided_at, decision_note, approval_route, submitted_at, last_submitted_at, created_at, decider:profiles!decided_by(full_name)', { count: 'exact' })
    .eq('user_id', profile.id)
    .order('start_date', { ascending: false })
    .range((page - 1) * PAGE_SIZE, page * PAGE_SIZE - 1)
  if (status) q = q.eq('status', status)
  if (type) q = q.eq('type', type)
  if (year) q = q.gte('start_date', `${year}-01-01`).lte('start_date', `${year}-12-31`)
  const { data, count } = await q
  const rows = (data ?? []) as unknown as Req[]

  const ids = rows.map((r) => r.id)
  const histRes = ids.length
    ? await supabase.from('leave_history').select('id, leave_id, action, note, created_at, actor_role, actor:profiles!actor_id(full_name)').in('leave_id', ids).order('created_at')
    : { data: [] }
  const history = (histRes.data ?? []) as unknown as Hist[]

  // Calendar sync state of these requests (update 0022). Row-level security keeps this to the owner,
  // and the table holds no calendar content — only which day is waiting, done or in trouble.
  let syncRows: (LeaveSyncRow & { leave_request_id: string })[] = []
  let conn: ConnectionState = { connected: false, needsReconnect: false, leaveSyncEnabled: false, writeGranted: false }
  let syncAvailable = false
  if (ids.length) {
    const [syncRes, connRes] = await Promise.all([
      supabase.from('leave_calendar_events').select('leave_request_id, work_date, desired_state, sync_status, google_event_id').in('leave_request_id', ids),
      supabase.from('calendar_connections').select('connection_status, leave_sync_enabled, leave_write_granted').eq('user_id', profile.id).eq('provider', 'google_calendar').maybeSingle(),
    ])
    syncAvailable = !syncRes.error
    syncRows = (syncRes.data ?? []) as unknown as (LeaveSyncRow & { leave_request_id: string })[]
    const c = connRes.data as { connection_status?: string; leave_sync_enabled?: boolean; leave_write_granted?: boolean } | null
    if (c) conn = {
      connected: true,
      needsReconnect: c.connection_status !== 'active',
      leaveSyncEnabled: Boolean(c.leave_sync_enabled),
      writeGranted: Boolean(c.leave_write_granted),
    }
    // Days that are due and were missed when the leave was decided (Google down, deploy, timeout) are
    // picked up here as well, so the employee rarely has to press Retry at all.
    if (syncRows.some((x) => x.sync_status === 'pending') && conn.connected && conn.writeGranted && !conn.needsReconnect) {
      await runLeaveCalendarSync({ userId: profile.id, limit: 10 })
      const fresh = await supabase.from('leave_calendar_events').select('leave_request_id, work_date, desired_state, sync_status, google_event_id').in('leave_request_id', ids)
      if (!fresh.error) syncRows = (fresh.data ?? []) as typeof syncRows
    }
  }
  // Shown on approved leave, and on anything that still has calendar days of its own (a cancelled
  // request whose events were removed, for instance). Never on drafts, pending or rejected requests.
  const syncFor = (leaveId: string, status: LeaveStatus) => {
    if (!syncAvailable) return null
    const rows = syncRows.filter((x) => x.leave_request_id === leaveId)
    if (!rows.length && status !== 'approved') return null
    return leaveSyncState(rows, conn)
  }

  const qs = (p: Record<string, string | number>) => {
    const u = new URLSearchParams({ tab: 'history' })
    const all: Record<string, string | number> = { status, type, year: year || '', ...p }
    for (const [k, v] of Object.entries(all)) if (v !== '' && !(k === 'page' && v === 1)) u.set(k, String(v))
    return `/leave?${u.toString()}`
  }

  return (
    <>
      <form className="card filters" method="get" aria-label="Filter leave history">
        <input type="hidden" name="tab" value="history" />
        <div className="filter-grid">
          <div className="fld">
            <label htmlFor="lh-status">Status</label>
            <select id="lh-status" name="status" defaultValue={status}>
              <option value="">Any status</option>
              {STATUSES.map((s) => <option key={s} value={s}>{LEAVE_STATUS_LABEL[s][0]}</option>)}
            </select>
          </div>
          <div className="fld">
            <label htmlFor="lh-type">Leave type</label>
            <select id="lh-type" name="type" defaultValue={type}>
              <option value="">All types</option>
              {(Object.keys(LEAVE_LABEL) as LeaveType[]).map((t) => <option key={t} value={t}>{LEAVE_LABEL[t]}</option>)}
            </select>
          </div>
          <div className="fld">
            <label htmlFor="lh-year">Year</label>
            <select id="lh-year" name="year" defaultValue={year ? String(year) : ''}>
              <option value="">All years</option>
              {[yearNow + 1, yearNow, yearNow - 1, yearNow - 2].map((y) => <option key={y} value={y}>{y}</option>)}
            </select>
          </div>
        </div>
        <div className="row">
          <button className="btn primary" type="submit"><Icon name="filter" size={15} /> Apply</button>
          {(status || type || year) && <Link className="btn ghost" href="/leave?tab=history">Clear</Link>}
        </div>
      </form>

      <section className="card flush">
        <div className="ch">
          <h2>My leave history</h2>
          <span className="muted sm">{count ?? 0} request{count === 1 ? '' : 's'}</span>
        </div>
        {rows.length === 0 ? (
          <Empty title="No leave requests found" icon="leave">Your leave requests and every approval decision will appear here.</Empty>
        ) : (
          <TableScroll label="Leave history">
            <table>
              <thead>
                <tr>
                  <th scope="col">Leave type</th>
                  <th scope="col">First day</th>
                  <th scope="col">Last day</th>
                  <th scope="col" className="num">Days</th>
                  <th scope="col">Reason</th>
                  <th scope="col">Submitted</th>
                  <th scope="col">Status</th>
                  <th scope="col">Decision</th>
                </tr>
              </thead>
              <tbody>
                {rows.map((r) => {
                  const [label, tone] = LEAVE_STATUS_LABEL[r.status]
                  const h = history.filter((x) => x.leave_id === r.id)
                  const decided = r.status === 'approved' || r.status === 'rejected' || r.status === 'changes'
                  return (
                    <tr key={r.id}>
                      <td><b>{LEAVE_LABEL[r.type]}</b>{r.half !== 'none' && <div className="muted xs">{r.half === 'AM' ? 'Morning' : 'Afternoon'} only</div>}</td>
                      <td className="nowrap">{fmtDate(r.start_date, { day: 'numeric', month: 'short', year: 'numeric' })}</td>
                      <td className="nowrap">{fmtDate(r.end_date, { day: 'numeric', month: 'short', year: 'numeric' })}</td>
                      <td className="num">{n1(r.days)}</td>
                      <td className="sm cell-wide">{r.reason || <span className="muted">—</span>}</td>
                      <td className="nowrap sm">{r.submitted_at ? fmtDateTime(r.submitted_at, org.timezone) : <span className="muted">Not submitted</span>}</td>
                      <td>
                        <Badge label={label} tone={tone} />
                        {r.status === 'approved' && r.end_date >= today && <AddToCalendar leave={r} />}
                        {(() => {
                          const st = syncFor(r.id, r.status)
                          if (!st) return r.status === 'approved' && r.end_date >= today && !syncAvailable
                            ? <div className="muted xs">Calendar sync unavailable — check database update 0022.</div>
                            : null
                          const tone = st === 'synced' || st === 'cancellation_synced' ? 'green' : st === 'failed' || st === 'reconnect' || st === 'left_behind' ? 'amber' : 'gray'
                          return (
                            <div className="leave-sync">
                              <Badge label={LEAVE_SYNC_TEXT[st]} tone={tone} />
                              {(st === 'failed' || st === 'pending' || (st === 'left_behind' && conn.connected && conn.writeGranted)) && (
                                <form action={retryLeaveCalendarSync}>
                                  <input type="hidden" name="id" value={r.id} />
                                  <SubmitButton className="btn link xs">Retry sync</SubmitButton>
                                </form>
                              )}
                              {st === 'reconnect' && <Link className="xs" href="/profile">Reconnect →</Link>}
                              {(st === 'permission_required' || st === 'disabled' || st === 'not_connected') && <Link className="xs" href="/profile">Set up calendar sync →</Link>}
                            </div>
                          )
                        })()}
                        {r.status === 'pending' && r.approval_route && <div className="muted xs">{waitingLabel(r.approval_route)}</div>}
                      </td>
                      <td className="sm cell-wide">
                        {decided && r.decided_at ? (
                          <>
                            <div>{r.decider?.full_name ?? 'Approver'} <span className="muted xs">· {fmtDateTime(r.decided_at, org.timezone)}</span></div>
                            {r.decision_note && <div>“{r.decision_note}”</div>}
                            {r.status === 'changes' && <Link href={`/leave?edit=${r.id}`}>Edit &amp; resubmit →</Link>}
                          </>
                        ) : (
                          <span className="muted">—</span>
                        )}
                        {h.length > 0 && (
                          <details className="mini-details">
                            <summary>Full history ({h.length})</summary>
                            <ol className="tline">
                              {h.map((x) => (
                                <li key={x.id}>
                                  <b>{x.action}</b> · {x.actor?.full_name ?? '—'}
                                  {x.actor_role && !['Submitted', 'Resubmitted', 'Edited', 'Cancelled'].includes(x.action) ? ` (${roleLabel(x.actor_role)})` : ''}
                                  <span className="muted xs"> · {fmtDateTime(x.created_at, org.timezone)}</span>
                                  {x.note && <div className="muted">“{x.note}”</div>}
                                </li>
                              ))}
                            </ol>
                          </details>
                        )}
                      </td>
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </TableScroll>
        )}
        <Pager page={page} pageSize={PAGE_SIZE} total={count ?? 0} hrefFor={(p) => qs({ page: p })} />
      </section>
    </>
  )
}
