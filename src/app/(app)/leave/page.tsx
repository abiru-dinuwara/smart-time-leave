import Link from 'next/link'
import { REQUEST_LEAVE } from '@/lib/priority-tasks'
import { requirePersonalWorkflow } from '@/lib/auth'
import { approverInfo } from '@/lib/routing'
import { TableScroll, Badge, Bar, Card, Empty, Flash, Notice, PageHead, Tabs, Tag, one, type SP } from '@/components/ui'
import { Icon } from '@/components/Icon'
import ConfirmButton from '@/components/ConfirmButton'
import Countdown from '../timesheet/Countdown'
import SubmitButton from '@/components/SubmitButton'
import { addDays, fmtDateTime, fmtRange, n1 } from '@/lib/dates'
import { LEAVE_LABEL, LEAVE_STATUS_LABEL, waitingLabel, type LeaveBalanceRow, type LeaveRequest, type TeamClash } from '@/lib/types'
import { cancelLeave, requestLeaveCancellation } from './actions'
import AddToCalendar from './AddToCalendar'
import CalendarFeedCard from './CalendarFeedCard'
import LeaveForm, { type LeaveFormMode } from './LeaveForm'
import LeaveHistory from './LeaveHistory'
import NewLeave from './NewLeave'

export const metadata = { title: 'My Leave' }

type Req = Pick<
  LeaveRequest,
  'id' | 'type' | 'start_date' | 'end_date' | 'half' | 'days' | 'reason' | 'status' | 'decided_at' | 'decision_note' | 'approval_route' | 'submitted_at' | 'last_submitted_at' | 'edit_until'
> & { decider: { full_name: string } | null }

const REQ_COLS = 'id, type, start_date, end_date, half, days, reason, status, decided_at, decision_note, approval_route, submitted_at, last_submitted_at, edit_until, decider:profiles!decided_by(full_name)'

/**
 * Pending requests are editable for 30 minutes after their latest (re)submission, until an
 * approver decides (update 0010). Display only — lr_update + leave_before_write decide.
 */
const pendingEditable = (r: Pick<Req, 'status' | 'decided_at' | 'edit_until'>, now: number) =>
  r.status === 'pending' && !r.decided_at && Boolean(r.edit_until) && new Date(r.edit_until as string).getTime() > now

export default async function LeavePage({ searchParams }: { searchParams: SP }) {
  // The CEO and the System Administrator have no personal leave: /leave redirects to the dashboard.
  const ctx = await requirePersonalWorkflow()
  const { supabase, profile, org, today } = ctx
  const sp = await searchParams
  const tab = one(sp.tab) === 'history' ? 'history' : 'overview'
  const editId = one(sp.edit)
  const year = Number(today.slice(0, 4))

  const tabs = (
    <Tabs
      current={tab}
      items={[
        { key: 'overview', label: 'Overview', href: '/leave' },
        { key: 'history', label: 'History', href: '/leave?tab=history' },
      ]}
    />
  )

  if (tab === 'history') {
    return (
      <>
        <PageHead title="My Leave" sub="All your leave requests, who decided them, when, and their comments." />
        <Flash ok={one(sp.ok)} error={one(sp.error)} />
        {tabs}
        <LeaveHistory ctx={ctx} sp={sp} />
      </>
    )
  }

  // Overview: balances + the requests that still need attention or are coming up.
  const [balRes, balNextRes, reqRes, cancelRes, clashRes, approver] = await Promise.all([
    supabase.rpc('leave_balance', { p_user: profile.id, p_year: year }),
    supabase.rpc('leave_balance', { p_user: profile.id, p_year: year + 1 }),
    supabase
      .from('leave_requests')
      .select(REQ_COLS)
      .eq('user_id', profile.id)
      .or(`status.in.(draft,pending,changes),and(status.eq.approved,end_date.gte.${today})`)
      .order('start_date')
      .limit(50),
    supabase.from('leave_cancellation_requests').select('leave_request_id, status, decision_note, created_at').eq('requested_by', profile.id).order('created_at', { ascending: false }),
    supabase.rpc('team_leave_clash', { p_start: today, p_end: addDays(today, 45), p_half: 'none' }),
    approverInfo(ctx),
  ])
  const balances = (balRes.data ?? []) as LeaveBalanceRow[]
  // next year's balance is shown as soon as anything is booked or requested in it (BUG-LV-05)
  const balancesNext = ((balNextRes.data ?? []) as LeaveBalanceRow[]).filter((b) => b.used + b.pending > 0)
  const loadErrors = [
    balRes.error && 'leave balances',
    reqRes.error && 'your requests',
    cancelRes.error && 'cancellation requests',
    clashRes.error && 'team availability',
  ].filter(Boolean) as string[]
  const requests = (reqRes.data ?? []) as unknown as Req[]
  const cancelRows = (cancelRes.data ?? []) as { leave_request_id: string; status: string; decision_note: string | null; created_at: string }[]
  // Cancellation requests have their own lifecycle; the underlying leave can remain approved while cancellation is pending.
  const pendingCancel = new Set(cancelRows.filter((c) => c.status === 'pending').map((c) => c.leave_request_id))
  const clash = (clashRes.data as TeamClash | null) ?? null

  // An edit link may point at a request that is not in the overview list (e.g. from a notification).
  let editing: Req | undefined = editId ? requests.find((r) => r.id === editId) : undefined
  if (editId && !editing) {
    const { data } = await supabase
      .from('leave_requests')
      .select(REQ_COLS)
      .eq('id', editId)
      .eq('user_id', profile.id)
      .maybeSingle()
    editing = (data as unknown as Req | null) ?? undefined
  }
  const now = Date.now()
  // An expired, decided or unknown edit link is refused with a clear message (the database refuses it too).
  let editRefused: string | null = null
  if (editId && !editing) editRefused = 'That leave request was not found.'
  if (editing && !(['draft', 'changes'].includes(editing.status) || pendingEditable(editing, now))) {
    editRefused = editing.status === 'pending'
      ? 'The 30-minute editing window for that request has closed. It stays pending with your approver; you can still cancel it.'
      : `That request is ${LEAVE_STATUS_LABEL[editing.status][0].toLowerCase()} and can no longer be edited.`
    editing = undefined
  }
  // Keep draft, returned and pending edits distinct so the form submits the correct intent.
  const editMode: LeaveFormMode | undefined = editing ? (editing.status === 'pending' ? 'pending' : editing.status === 'changes' ? 'changes' : 'draft') : undefined

  const toForm = (r: Req) => ({ id: r.id, type: r.type, start_date: r.start_date, end_date: r.end_date, half: r.half, reason: r.reason })
  const formRequested = one(sp.new) === '1' || Boolean(one(sp.error))
  const needsChanges = requests.filter((r) => r.status === 'changes')
  // Pending requests always follow the CURRENT assigned approver (re-routed when it changes).
  const waitingFor = () => approver.approverName ?? (approver.level ? `your ${approver.level}` : 'your approver')

  return (
    <>
      <PageHead className="priority-page-head" title={editing ? 'Edit leave request' : formRequested ? 'Request leave' : 'My Leave'} sub={approver.sentence}>
        {!editing && !formRequested && <Link className="btn primary" href={REQUEST_LEAVE}><Icon name="plus" size={16}/> Request leave</Link>}
        {(editing || formRequested) && <Link className="btn" href="/leave">Back to leave overview</Link>}
        <Link className="btn" href="/leave?tab=history">View full history</Link>
      </PageHead>
      <Flash ok={one(sp.ok)} error={one(sp.error) ?? editRefused ?? undefined} />
      {tabs}
      {loadErrors.length > 0 && (
        <Notice kind="bad">Some information could not be loaded ({loadErrors.join(', ')}). What is shown below may be incomplete — refresh to try again.</Notice>
      )}

      <div className="stats leave-balances priority-leave-balances" aria-label="Leave balances">
        {[...balances.map((b) => ({ ...b, y: year })), ...balancesNext.map((b) => ({ ...b, y: year + 1 }))].filter((b) => b.allocated != null || b.used + b.pending > 0).map((b) => (
          <div className="stat" key={`${b.type}-${b.y}`}>
            <div className="stat-top">
              <span className="l">{LEAVE_LABEL[b.type]} · {b.y}</span>
              <span className="stat-ic"><Icon name="leave" size={16} /></span>
            </div>
            <div className="v">{b.remaining == null ? 'Unlimited' : <>{n1(b.remaining)}<small> days left</small></>}</div>
            <div className="s">{b.allocated == null ? `No annual limit · ${n1(b.used)} used · ${n1(b.pending)} pending` : `${n1(b.used)} used · ${n1(b.pending)} pending · of ${n1(b.allocated)}`}</div>
            {b.allocated ? <div style={{ marginTop: 8 }}><Bar value={(b.used + b.pending) / b.allocated} tone={(b.remaining ?? 0) <= 0 ? 'r' : undefined} label={`${LEAVE_LABEL[b.type]} used or pending`} /></div> : null}
          </div>
        ))}
      </div>

      {needsChanges.length > 0 && !editing && (
        <Notice kind="warn" title="A request needs your changes">Use <b>Edit &amp; resubmit</b> below.</Notice>
      )}

      <div className={`leave-dashboard-grid mb${editing || formRequested ? ' leave-form-first' : ''}`}>
        <div className="leave-context-column">
        <section className="card leave-compose" id="leave-form" aria-label="Leave request form">
          {editing ? (
            <>
              <div className="ch"><h2>{editMode === 'pending' ? 'Edit pending request' : 'Edit request'}</h2></div>
              {editMode === 'pending' && <p className="muted sm" style={{ marginBottom: 8 }}>{waitingLabel(approver.route, approver.approverName)}</p>}
              {editing.decision_note && editMode !== 'pending' && <Notice kind="info">{editing.decider?.full_name ?? 'Your approver'} said: “{editing.decision_note}”</Notice>}
              <LeaveForm today={today} req={toForm(editing)} approver={approver} mode={editMode} editUntil={editing.edit_until} />
            </>
          ) : formRequested ? (
            <>
              <div className="ch"><h2>New leave request</h2></div>
              <NewLeave today={today} approver={approver} />
            </>
          ) : (
            <details className="form">
              <summary className="btn primary"><Icon name="plus" size={16} /> New leave request</summary>
              {/* Optional plain-language assistant ("off next Friday afternoon") that pre-fills the normal form. */}
              <NewLeave today={today} approver={approver} />
            </details>
          )}
        </section>
        {clash && (
          <details className="card priority-disclosure team-leave">
            <summary><span><b>Team leave</b><small>Next 45 days{clash.affected > 0 ? ` · ${clash.affected} affected` : ''}</small></span><Icon name="right" size={17}/></summary>
            <div className="disclosure-content">
            {clash.affected === 0 ? (
              <p className="muted sm">No one on your team has booked or requested leave in the next 45 days. Check here before you request time off.</p>
            ) : (
              <>
                <p className="hint-line" style={{ marginBottom: 8 }}>
                  {clash.affected} colleague{clash.affected === 1 ? '' : 's'} on your team {clash.affected === 1 ? 'is' : 'are'} away or awaiting approval in the next 45 days. When you choose dates in the form, it shows who is off on exactly those dates. This is a heads-up only — it never blocks your request.
                </p>
                <ul className="list">
                  {clash.members.map((m, i) => (
                    <li className="li" key={i}>
                      <div className="grow">
                        <div className="t sm">{m.name}</div>
                        <div className="muted xs">{fmtRange(m.start_date, m.end_date)}{m.half ? ` · ${m.half === 'AM' ? 'morning' : 'afternoon'}` : ''}</div>
                      </div>
                      <Badge label={m.status === 'approved' ? 'Approved' : 'Pending'} tone={m.status === 'approved' ? 'green' : 'amber'} />
                    </li>
                  ))}
                </ul>
              </>
            )}
          </div></details>
        )}
        </div>

      <section className="card flush leave-request-list">
        <div className="ch">
          <h2>Active &amp; upcoming requests</h2>
          <Link className="btn s ghost" href="/leave?tab=history">All history →</Link>
        </div>
        {requests.length === 0 ? (
          <Empty title="Nothing active" icon="leave">Drafts, pending and upcoming approved leave appear here. Use “New leave request” to get started.</Empty>
        ) : (
          <TableScroll label="Active and upcoming leave requests">
            <table>
              <thead>
                <tr><th scope="col">Dates</th><th scope="col">Type</th><th scope="col" className="num">Days</th><th scope="col">Status</th><th scope="col">Approval</th><th scope="col"><span className="sr">Actions</span></th></tr>
              </thead>
              <tbody>
                {requests.map((r) => {
                  const [label, tone] = LEAVE_STATUS_LABEL[r.status]
                  // Approved leave can never be cancelled by the requester (enforced in the database).
                  // Drafts are cancelled (kept), never deleted.
                  const canCancel = r.status === 'pending' || r.status === 'changes' || r.status === 'draft'
                  const editable = pendingEditable(r, now)
                  return (
                    <tr key={r.id}>
                      <td className="nowrap"><b>{fmtRange(r.start_date, r.end_date)}</b>{r.half !== 'none' && <div className="muted xs">{r.half === 'AM' ? 'Morning' : 'Afternoon'}</div>}</td>
                      <td>{LEAVE_LABEL[r.type]}</td>
                      <td className="num">{n1(r.days)}</td>
                      <td><Badge label={label} tone={tone} />{r.status === 'approved' && r.end_date >= today && <AddToCalendar leave={r} />}</td>
                      <td className="sm">
                        {r.status === 'pending' && (
                          <>
                            {waitingLabel(approver.route, approver.approverName)}{r.last_submitted_at ? <span className="muted xs"> · sent {fmtDateTime(r.last_submitted_at, org.timezone)}</span> : null}
                            <div className="xs">
                              {editable && r.edit_until ? <>Editing time remaining: <Countdown until={r.edit_until} /></> : <span className="muted">Editing window closed</span>}
                            </div>
                          </>
                        )}
                        {(r.status === 'approved' || r.status === 'changes') && r.decided_at && (
                          <>
                            {r.status === 'approved' ? 'Approved' : 'Changes requested'} by {r.decider?.full_name ?? 'your approver'}
                            <span className="muted xs"> · {fmtDateTime(r.decided_at, org.timezone)}</span>
                          </>
                        )}
                        {r.status === 'draft' && <span className="muted">Not submitted</span>}
                        {pendingCancel.has(r.id) && <div className="xs"><Tag tone="primary">Cancellation requested</Tag> waiting for {waitingFor()}</div>}
                        {r.decision_note && <div>“{r.decision_note}”</div>}
                      </td>
                      <td className="right nowrap">
                        {(r.status === 'draft' || r.status === 'changes') && (
                          <Link className="btn s" href={`/leave?edit=${r.id}`}>{r.status === 'changes' ? 'Edit & resubmit' : 'Edit'}</Link>
                        )}
                        {editable && <Link className="btn s" href={`/leave?edit=${r.id}`}>Edit Request</Link>}
                        {canCancel && (
                          <form action={cancelLeave} className="inline">
                            <input type="hidden" name="id" value={r.id} />
                            <ConfirmButton className="btn s danger" confirmClassName="btn danger-solid" title="Cancel this leave request?" message={<p>{LEAVE_LABEL[r.type]}, {fmtRange(r.start_date, r.end_date)}. {r.status === 'pending' ? 'Your approver will be told it was cancelled.' : ''} The request is kept in your history as cancelled. This cannot be undone.</p>} confirmLabel="Cancel request">Cancel</ConfirmButton>
                          </form>
                        )}
                        {r.status === 'approved' && r.start_date > today && !pendingCancel.has(r.id) && (
                          <details className="form">
                            <summary className="btn s danger">Request cancellation</summary>
                            <form action={requestLeaveCancellation} style={{ marginTop: 8, textAlign: 'left' }}>
                              <input type="hidden" name="id" value={r.id} />
                              <div className="fld">
                                <label htmlFor={`cx-${r.id}`}>Reason for cancelling</label>
                                <textarea id={`cx-${r.id}`} name="reason" rows={2} maxLength={1000} required placeholder="Why do you no longer need this approved leave?" />
                              </div>
                              <SubmitButton pendingLabel="Sending…">Send to {waitingFor()}</SubmitButton>
                              <p className="hint-line" style={{ marginTop: 6 }}>Approved leave stays booked until your approver agrees to cancel it.</p>
                            </form>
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
      </section>
      </div>

      <CalendarFeedCard ctx={ctx} />
    </>
  )
}
