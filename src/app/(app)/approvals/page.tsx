import Link from 'next/link'
import { requireApprover } from '@/lib/auth'
import { fetchApprovalRecords } from '@/lib/approval-records'
import { Badge, Empty, Flash, KV, Notice, PageHead, Person, Tabs, Tag, one, type SP } from '@/components/ui'
import { Icon } from '@/components/Icon'
import ConfirmButton from '@/components/ConfirmButton'
import { entryMinutes, fmtDateLong, fmtDateTime, fmtMinutes, fmtRange, fmtTime, hhmm, n1 } from '@/lib/dates'
import { LEAVE_LABEL, roleLabel, ROUTE_LABEL, type ApprovalRecord, type AppRole, type LeaveType, type StoredRole, type StoredRoute, type TimeEntry } from '@/lib/types'
import { decideCancellation, decideLeave, decideTimesheet, resolveConflict } from './actions'
import DecisionControls from './DecisionControls'

export const metadata = { title: 'Approvals' }

type Ent = Pick<TimeEntry, 'id' | 'task' | 'description' | 'start_time' | 'end_time' | 'break_min'> & {
  project: { code: string; name: string } | null
}
type Who = { full_name: string; role: StoredRole; position: string | null; department: string | null }
type Cx = {
  id: string
  request_reason: string
  approval_route: StoredRoute | null
  created_at: string
  requested_by: string
  leave: { type: LeaveType; start_date: string; end_date: string; half: 'none' | 'AM' | 'PM'; approval_route: StoredRoute | null } | null
  requester: Who | null
}
type Cf = {
  id: string
  user_id: string
  work_date: string
  created_at: string
  leave: { type: LeaveType; start_date: string; end_date: string; approval_route: StoredRoute | null } | null
  owner: Who | null
}

const QUEUE_LIMIT = 200
const TABS = ['leave', 'timesheets', 'cancellations', 'conflicts'] as const

function RouteTag({ r }: { r: ApprovalRecord }) {
  return <Tag tone="primary">{r.route ? `Routed to ${ROUTE_LABEL[r.route]}` : 'Routing'} · {roleLabel(r.owner_role)}</Tag>
}

function sub(role: AppRole) {
  return role === 'ceo'
    ? 'Requests from the CHRO assigned to you. The CEO approves nothing else.'
    : role === 'chro'
      ? 'Requests from the Managers and HR staff assigned to you. Your own requests go to your assigned CEO.'
      : 'Requests from the Employees, Team Leaders and Project Managers assigned to you. Your own requests go to your assigned CHRO.'
}

export default async function ApprovalsPage({ searchParams }: { searchParams: SP }) {
  const { supabase, profile, org } = await requireApprover()
  const sp = await searchParams
  const tabParam = one(sp.tab)
  const tab = (TABS as readonly string[]).includes(tabParam ?? '') ? (tabParam as (typeof TABS)[number]) : 'leave'

  // Leave + timesheets: only what I can decide right now, oldest first (routing applied in the database).
  const { rows, error } = await fetchApprovalRecords(supabase, { sort: 'submitted', dir: 'asc' }, { limit: QUEUE_LIMIT, actionable: true })
  const leave = rows.filter((r) => r.kind === 'leave')
  const sheets = rows.filter((r) => r.kind === 'timesheet')

  // Cancellations + conflicts (migration 0006), scoped by row-level security, then
  // narrowed to the ones THIS approver may actually decide/resolve (database routing).
  const [cxRes, cfRes] = await Promise.all([
    supabase
      .from('leave_cancellation_requests')
      .select('id, request_reason, approval_route, created_at, requested_by, leave:leave_requests!leave_request_id(type, start_date, end_date, half, approval_route), requester:profiles!requested_by(full_name, role, position, department)')
      .eq('status', 'pending')
      .order('created_at'),
    supabase
      .from('time_leave_conflicts')
      .select('id, user_id, work_date, created_at, leave:leave_requests!leave_request_id(type, start_date, end_date, approval_route), owner:profiles!user_id(full_name, role, position, department)')
      .eq('status', 'open')
      .order('work_date'),
  ])
  const cxRaw = (cxRes.data ?? []) as unknown as Cx[]
  const cfRaw = (cfRes.data ?? []) as unknown as Cf[]
  const [cxOk, cfOk] = await Promise.all([
    // A cancellation is decided on its own (current) route; a conflict by the employee's assigned approver.
    Promise.all(cxRaw.map((c) => (c.approval_route ? supabase.rpc('can_decide_request', { p_emp: c.requested_by, p_route: c.approval_route }) : Promise.resolve({ data: false })))),
    Promise.all(cfRaw.map((c) => supabase.rpc('can_decide_leave', { p_emp: c.user_id }))),
  ])
  const cancellations = cxRaw.filter((_, i) => Boolean(cxOk[i].data))
  const conflicts = cfRaw.filter((_, i) => Boolean(cfOk[i].data))

  const reviewRes = tab === 'timesheets' && sheets.length
    ? await supabase.rpc('timesheet_review_content', { p_sheets: sheets.map((s) => s.request_id) })
    : { data: [], error: null }
  const review = new Map(((reviewRes.data ?? []) as { request_id: string; review_revision: string; entries: Ent[] }[])
    .map((r) => [r.request_id, r]))
  const leaveRes = tab === 'leave' && leave.length
    ? await supabase.from('leave_requests')
        .select('id, review_revision, type, start_date, end_date, half, days, reason, last_submitted_at')
        .eq('status', 'pending').in('id', leave.map((r) => r.request_id))
    : { data: [], error: null }
  const leaveVersions = new Map((leaveRes.data ?? []).map((r) => [r.id, r]))
  const actionsFailed = [...cxOk, ...cfOk].some((r) => 'error' in r && Boolean(r.error))
  if (error || cxRes.error || cfRes.error || reviewRes.error || leaveRes.error || actionsFailed) {
    throw new Error('Approvals could not be loaded.')
  }
  const leaveRevision = (r: ApprovalRecord) => {
    const v = leaveVersions.get(r.request_id)
    if (v && v.type === r.leave_type && v.start_date === r.start_date && v.end_date === r.end_date
      && v.half === r.half && Number(v.days) === Number(r.days) && v.reason === r.reason
      && v.last_submitted_at === r.last_submitted_at) return v.review_revision as string
    return null
  }
  const now = Date.now()

  return (
    <>
      <PageHead title="Approvals" sub={sub(profile.role)}>
        <Link className="btn" href="/approvals/history"><Icon name="history" size={16} /> Approval history</Link>
      </PageHead>
      <Flash ok={one(sp.ok)} error={one(sp.error)} />
      {error && <Notice kind="bad">Approvals could not be loaded: {error}</Notice>}

      <Tabs
        current={tab}
        items={[
          { key: 'leave', label: 'Leave requests', href: '/approvals', count: leave.length },
          { key: 'timesheets', label: 'Daily timesheets', href: '/approvals?tab=timesheets', count: sheets.length },
          { key: 'cancellations', label: 'Cancellations', href: '/approvals?tab=cancellations', count: cancellations.length },
          { key: 'conflicts', label: 'Conflicts', href: '/approvals?tab=conflicts', count: conflicts.length },
        ]}
      />
      {rows.length >= QUEUE_LIMIT && <Notice kind="info">Showing the {QUEUE_LIMIT} oldest requests. Decide these first to see more.</Notice>}

      {tab === 'leave' &&
        (leave.length === 0 ? (
          <section className="card"><Empty title="You're all caught up" icon="check">New leave requests that need your decision will appear here.</Empty></section>
        ) : (
          <div className="stack">
            {leave.map((r) => {
              const revision = leaveRevision(r)
              return (
              <section className="card appr" key={r.request_id} aria-label={`Leave request from ${r.owner_name}`}>
                <div className="appr-head">
                  <Person name={r.owner_name} sub={[r.owner_position ?? roleLabel(r.owner_role), r.owner_department].filter(Boolean).join(' · ')} />
                  <div className="row"><RouteTag r={r} /><Badge label="Pending" tone="amber" /></div>
                </div>
                <KV
                  items={[
                    ['Leave type', r.leave_type ? LEAVE_LABEL[r.leave_type] : '—'],
                    ['Dates', <>{fmtRange(r.start_date as string, r.end_date as string)}{r.half && r.half !== 'none' ? ` (${r.half === 'AM' ? 'morning' : 'afternoon'})` : ''}</>],
                    ['Working days', n1(Number(r.days ?? 0))],
                    ['Reason', r.reason || <span className="muted">—</span>],
                    ['Submitted', r.last_submitted_at && r.last_submitted_at !== r.submitted_at
                      ? <>{fmtDateTime(r.last_submitted_at, org.timezone)} <span className="muted xs">(resubmitted)</span></>
                      : r.submitted_at ? fmtDateTime(r.submitted_at, org.timezone) : '—'],
                  ]}
                />
                {revision ? (
                  <form action={decideLeave} className="decide">
                    <input type="hidden" name="id" value={r.request_id} />
                    <input type="hidden" name="revision" value={revision} />
                    <DecisionControls uid={r.request_id} what="leave request" who={r.owner_name} />
                  </form>
                ) : <Notice kind="warn">This request changed. Refresh before reviewing it.</Notice>}
              </section>
            )})}
          </div>
        ))}

      {tab === 'timesheets' &&
        (sheets.length === 0 ? (
          <section className="card"><Empty title="No timesheets waiting" icon="check">Submitted daily timesheets that need your review will appear here.</Empty></section>
        ) : (
          <div className="stack">
            {sheets.map((r) => {
              const snapshot = review.get(r.request_id)
              const list = snapshot?.entries ?? []
              const total = list.reduce((s, e) => s + entryMinutes(e), 0)
              const stillEditable = !!r.edit_until && new Date(r.edit_until).getTime() > now
              return (
                <section className="card appr" key={r.request_id} aria-label={`Timesheet from ${r.owner_name} for ${r.work_date}`}>
                  <div className="appr-head">
                    <Person name={r.owner_name} sub={fmtDateLong(r.work_date as string)} />
                    <div className="row">
                      <RouteTag r={r} />
                      <span className="hours">{fmtMinutes(total)}</span>
                      <Badge label={r.resubmissions > 0 ? 'Resubmitted' : 'Pending'} tone="amber" />
                    </div>
                  </div>
                  <p className="muted sm">
                    Submitted {r.submitted_at ? fmtDateTime(r.submitted_at, org.timezone) : '—'}
                    {r.resubmissions > 0 && r.last_submitted_at ? ` · resubmitted ${fmtDateTime(r.last_submitted_at, org.timezone)}` : ''}
                    {stillEditable && r.edit_until ? ` · the requester can still edit until ${fmtTime(r.edit_until, org.timezone)} (your decision ends that)` : ''}
                  </p>
                  <div className="tw bordered">
                    <table>
                      <caption className="sr">Time entries</caption>
                      <thead>
                        <tr><th scope="col">Time</th><th scope="col">Project &amp; task</th><th scope="col" className="num">Break</th><th scope="col" className="num">Hours</th></tr>
                      </thead>
                      <tbody>
                        {list.map((e) => (
                          <tr key={e.id}>
                            <td className="nowrap">{hhmm(e.start_time)}–{hhmm(e.end_time)}</td>
                            <td><Tag>{e.project?.code}</Tag> <b>{e.task}</b><div className="muted sm">{e.description}</div></td>
                            <td className="num nowrap">{e.break_min} min</td>
                            <td className="num">{fmtMinutes(entryMinutes(e))}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                  {snapshot && list.length ? <form action={decideTimesheet} className="decide">
                    <input type="hidden" name="user" value={r.owner_id} />
                    <input type="hidden" name="date" value={r.work_date as string} />
                    <input type="hidden" name="revision" value={snapshot.review_revision} />
                    <DecisionControls uid={r.request_id} what="timesheet" who={r.owner_name} />
                  </form> : <Notice kind="warn">This timesheet changed. Refresh before reviewing it.</Notice>}
                </section>
              )
            })}
          </div>
        ))}

      {tab === 'cancellations' &&
        (cancellations.length === 0 ? (
          <section className="card"><Empty title="No cancellation requests" icon="check">Requests to cancel already-approved leave will appear here.</Empty></section>
        ) : (
          <div className="stack">
            {cancellations.map((c) => (
              <section className="card appr" key={c.id} aria-label={`Cancellation request from ${c.requester?.full_name ?? 'employee'}`}>
                <div className="appr-head">
                  <Person name={c.requester?.full_name ?? '—'} sub={[c.requester?.position ?? (c.requester ? roleLabel(c.requester.role) : ''), c.requester?.department].filter(Boolean).join(' · ')} />
                  <Badge label="Cancellation requested" tone="amber" />
                </div>
                <KV
                  items={[
                    ['Approved leave', c.leave ? <>{LEAVE_LABEL[c.leave.type]} · {fmtRange(c.leave.start_date, c.leave.end_date)}{c.leave.half !== 'none' ? ` (${c.leave.half === 'AM' ? 'morning' : 'afternoon'})` : ''}</> : '—'],
                    ['Reason for cancelling', c.request_reason || <span className="muted">—</span>],
                    ['Requested', fmtDateTime(c.created_at, org.timezone)],
                  ]}
                />
                <form action={decideCancellation} className="decide">
                  <input type="hidden" name="id" value={c.id} />
                  <div className="fld">
                    <label htmlFor={`cxn-${c.id}`}>Decision comment</label>
                    <textarea id={`cxn-${c.id}`} name="note" rows={2} maxLength={500} placeholder="Required when refusing. The employee will see this." />
                  </div>
                  <div className="row decide-row">
                    <ConfirmButton name="decision" value="approved" className="btn success" title="Approve this cancellation?" message={<p>The approved leave for {c.requester?.full_name ?? 'this employee'} will be cancelled and its balance and absence records released. This is recorded in the leave history.</p>} confirmLabel="Approve cancellation">Approve cancellation</ConfirmButton>
                    <ConfirmButton name="decision" value="rejected" className="btn danger" confirmClassName="btn danger-solid" title="Refuse this cancellation?" message={<p>The leave stays approved. Your comment is sent to {c.requester?.full_name ?? 'the employee'}.</p>} confirmLabel="Refuse" requireField="note" requireMessage="Add a comment explaining why.">Refuse</ConfirmButton>
                  </div>
                </form>
              </section>
            ))}
          </div>
        ))}

      {tab === 'conflicts' &&
        (conflicts.length === 0 ? (
          <section className="card"><Empty title="No open conflicts" icon="check">When someone has logged work on a day they also have approved leave, it appears here for you to resolve.</Empty></section>
        ) : (
          <div className="stack">
            {conflicts.map((c) => (
              <section className="card appr" key={c.id} aria-label={`Conflict for ${c.owner?.full_name ?? 'employee'} on ${c.work_date}`}>
                <div className="appr-head">
                  <Person name={c.owner?.full_name ?? '—'} sub={[c.owner?.position ?? (c.owner ? roleLabel(c.owner.role) : ''), c.owner?.department].filter(Boolean).join(' · ')} />
                  <Badge label="Work/leave conflict" tone="red" />
                </div>
                <KV
                  items={[
                    ['Day', fmtDateLong(c.work_date)],
                    ['Approved leave', c.leave ? <>{LEAVE_LABEL[c.leave.type]} · {fmtRange(c.leave.start_date, c.leave.end_date)}</> : '—'],
                  ]}
                />
                <Notice kind="info">The employee logged work on a day they also have approved leave. Their logged time and the leave are both kept — decide how this stands, then record it below. Nothing the employee submitted is deleted.</Notice>
                <form action={resolveConflict} className="decide">
                  <input type="hidden" name="id" value={c.id} />
                  <div className="fld">
                    <label htmlFor={`cfa-${c.id}`}>How was this resolved?</label>
                    <select id={`cfa-${c.id}`} name="action" defaultValue="accepted">
                      <option value="accepted">Accept as-is (the logged work stands alongside the leave)</option>
                      <option value="timesheet_corrected">The timesheet was corrected offline</option>
                      <option value="other">Other (explain below)</option>
                    </select>
                  </div>
                  <div className="fld">
                    <label htmlFor={`cfn-${c.id}`}>Resolution note</label>
                    <textarea id={`cfn-${c.id}`} name="note" rows={2} maxLength={500} placeholder="Explain how this was handled. The employee will see this." />
                  </div>
                  <div className="row decide-row">
                    <ConfirmButton name="_" value="go" className="btn success" title="Mark this conflict resolved?" message={<p>This records how the conflict was handled and notifies {c.owner?.full_name ?? 'the employee'}. It does not delete any time entry or leave.</p>} confirmLabel="Mark resolved" requireField="note" requireMessage="Add a resolution note first.">Mark resolved</ConfirmButton>
                  </div>
                </form>
              </section>
            ))}
          </div>
        ))}
    </>
  )
}
