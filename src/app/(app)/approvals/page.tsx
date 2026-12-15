import Link from 'next/link'
import type { ReactNode } from 'react'
import { requireApprover } from '@/lib/auth'
import { fetchApprovalRecords } from '@/lib/approval-records'
import { TableScroll, Badge, Empty, Flash, KV, Notice, PageHead, Person, Tabs, Tag, one, type SP } from '@/components/ui'
import { Icon } from '@/components/Icon'
import ConfirmButton from '@/components/ConfirmButton'
import { entryMinutes, fmtDateLong, fmtDateTime, fmtMinutes, fmtRange, fmtTime, hhmm, n1 } from '@/lib/dates'
import { LEAVE_LABEL, roleLabel, rolesApprovedBy, ROUTE_LABEL, type ApprovalRecord, type AppRole, type LeaveType, type StoredRole, type StoredRoute, type TimeEntry } from '@/lib/types'
import { decideCancellation, decideLeave, decideTimesheet, resolveConflict } from './actions'
import DecisionControls from './DecisionControls'

export const metadata = { title: 'Approvals' }

type Ent = Pick<TimeEntry, 'id' | 'user_id' | 'work_date' | 'task' | 'description' | 'start_time' | 'end_time' | 'break_min' | 'outside_dates_note'> & {
  project: { code: string; name: string } | null
}
/** The current content + server-generated revision of a pending leave request (read together). */
type LeaveRev = { id: string; revision: number; type: LeaveType; start_date: string; end_date: string; half: 'none' | 'AM' | 'PM'; days: number; reason: string; status: string }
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

/** Teammate leave overlapping a request being decided (BUG-003). No leave reasons. */
type Clash = { name: string; status: 'pending' | 'approved'; start_date: string; end_date: string; half: 'none' | 'AM' | 'PM' }
type ClashRow = Omit<Clash, 'name'> & { id: string; user_id: string; person: { full_name: string; manager_id: string | null; active: boolean } | null }

function ClashWarning({ list }: { list: Clash[] }) {
  const people = new Set(list.map((c) => c.name)).size
  return (
    <Notice kind="warn" title={`Team clash: ${people} other team member${people === 1 ? ' is' : 's are'} also off during these dates`}>
      <ul className="clash-list">
        {list.map((c, i) => (
          <li key={i}>
            <b>{c.name}</b> — {fmtRange(c.start_date, c.end_date)}{c.half !== 'none' ? ` (${c.half === 'AM' ? 'morning' : 'afternoon'})` : ''}{' '}
            <Badge label={c.status === 'approved' ? 'Approved' : 'Pending'} tone={c.status === 'approved' ? 'green' : 'amber'} />
          </li>
        ))}
      </ul>
      <div className="muted xs">This is a warning only. You can still approve, reject or request changes.</div>
    </Notice>
  )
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

function QueueItem({ label, open, summary, children }: { label: string; open: boolean; summary: ReactNode; children: ReactNode }) {
  return (
    <details className="appr" open={open} aria-label={label}>
      <summary className="appr-head">
        <span className="appr-heading">{summary}</span>
        <Icon name="right" size={16} />
      </summary>
      <div className="appr-body">{children}</div>
    </details>
  )
}

export default async function ApprovalsPage({ searchParams }: { searchParams: SP }) {
  const { supabase, profile, org } = await requireApprover()
  const sp = await searchParams
  const tabParam = one(sp.tab)
  const tab = (TABS as readonly string[]).includes(tabParam ?? '') ? (tabParam as (typeof TABS)[number]) : 'leave'

  // Leave + timesheets: only what I can decide right now, oldest first (routing applied in the database).
  const { rows, error } = await fetchApprovalRecords(supabase, { sort: 'submitted', dir: 'asc' }, { limit: QUEUE_LIMIT, actionable: true })
  // Who is assigned to me as approver (profiles.manager_id). Shown so an empty queue is
  // explained: requests only reach the approver assigned in Reporting Hierarchy.
  const { data: assignedRows } = await supabase
    .from('profiles')
    .select('full_name, role')
    .eq('manager_id', profile.id)
    .eq('active', true)
    // only roles that route to my role really reach me (same rule as public._assigned_approver)
    .in('role', rolesApprovedBy(profile.role))
    .order('full_name')
  const assigned = (assignedRows ?? []) as { full_name: string; role: AppRole }[]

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
  const conflictDays = new Set(cfRaw.map((c) => `${c.user_id}|${c.work_date}`))

  // Leave: the content shown and the revision submitted with a decision come from the SAME
  // row read, so the approver always decides exactly the version on screen (update 0011).
  const leaveRev = new Map<string, LeaveRev>()
  let revError: string | null = null
  if (tab === 'leave' && leave.length) {
    const { data, error: e } = await supabase
      .from('leave_requests')
      .select('id, revision, type, start_date, end_date, half, days, reason, status')
      .in('id', leave.map((r) => r.request_id))
    if (e) revError = e.message
    for (const l of (data ?? []) as LeaveRev[]) leaveRev.set(l.id, l)
  }

  // BUG-003 (STLA-061): team-clash warning for the approver. Teammates = other active
  // people with the same assigned approver as the requester (the same rule as the
  // requester's own clash preview, public.team_leave_clash). Only pending/approved
  // leave counts. This is information only: it never blocks or rejects the request.
  // Row-level security already limits which leave this approver can read.
  const clashesOf = new Map<string, Clash[]>()
  let clashError: string | null = null
  if (tab === 'leave' && leave.length) {
    const spans = leave.map((r) => {
      const cur = leaveRev.get(r.request_id)
      return { r, start: (cur?.start_date ?? r.start_date) as string, end: (cur?.end_date ?? r.end_date) as string, half: cur?.half ?? r.half ?? 'none' }
    }).filter((s) => s.start && s.end)
    if (spans.length) {
      const minStart = spans.reduce((m, s) => (s.start < m ? s.start : m), spans[0].start)
      const maxEnd = spans.reduce((m, s) => (s.end > m ? s.end : m), spans[0].end)
      const owners = [...new Set(spans.map((s) => s.r.owner_id))]
      const [{ data: ownerRows, error: oErr }, { data: others, error: lErr }] = await Promise.all([
        supabase.from('profiles').select('id, manager_id').in('id', owners),
        supabase
          .from('leave_requests')
          .select('id, user_id, status, start_date, end_date, half, person:profiles!user_id(full_name, manager_id, active)')
          .in('status', ['pending', 'approved'])
          .lte('start_date', maxEnd)
          .gte('end_date', minStart),
      ])
      if (oErr || lErr) clashError = (oErr ?? lErr)!.message
      const mgrOf = new Map(((ownerRows ?? []) as { id: string; manager_id: string | null }[]).map((p) => [p.id, p.manager_id]))
      const pool = (others ?? []) as unknown as ClashRow[]
      for (const s of spans) {
        const mgr = mgrOf.get(s.r.owner_id)
        if (!mgr) continue
        const hits = pool.filter((o) =>
          o.id !== s.r.request_id &&
          o.user_id !== s.r.owner_id &&
          o.person?.active !== false &&
          o.person?.manager_id === mgr &&
          o.start_date <= s.end && o.end_date >= s.start &&
          // two different halves of the same single day do not clash
          !(s.half !== 'none' && o.half !== 'none' && s.start === s.end && o.start_date === s.start && o.end_date === s.end && o.half !== s.half),
        )
        if (hits.length) {
          clashesOf.set(s.r.request_id, hits
            .map((o) => ({ name: o.person?.full_name ?? 'A team member', status: o.status, start_date: o.start_date, end_date: o.end_date, half: o.half }))
            .sort((a, b) => a.start_date.localeCompare(b.start_date) || a.name.localeCompare(b.name)))
        }
      }
    }
  }

  // Timesheets: the revision is read BEFORE the entries. If the employee edits in between,
  // the approver sees the newer entries with the older revision and the decision is refused —
  // never the other way round.
  const sheetRev = new Map<string, number>()
  if (tab === 'timesheets' && sheets.length) {
    const { data, error: e } = await supabase
      .from('daily_timesheets')
      .select('user_id, work_date, revision')
      .in('user_id', [...new Set(sheets.map((s) => s.owner_id))])
      .in('work_date', [...new Set(sheets.map((s) => s.work_date as string))])
    if (e) revError = e.message
    for (const t of (data ?? []) as { user_id: string; work_date: string; revision: number }[]) sheetRev.set(`${t.user_id}|${t.work_date}`, t.revision)
  }

  // One query for all entries of the timesheets shown (no per-card queries).
  let entries: Ent[] = []
  let entriesError: string | null = null
  if (tab === 'timesheets' && sheets.length) {
    const users = [...new Set(sheets.map((s) => s.owner_id))]
    const dates = [...new Set(sheets.map((s) => s.work_date as string))]
    const { data, error: entErr } = await supabase
      .from('time_entries')
      // '*' so the 0013 explanation column is included when present without breaking older databases
      .select('*, project:projects(code,name)')
      .in('user_id', users)
      .in('work_date', dates)
      .order('start_time')
    if (entErr) entriesError = entErr.message
    entries = (data ?? []) as unknown as Ent[]
  }
  const entriesOf = (r: ApprovalRecord) => entries.filter((e) => e.user_id === r.owner_id && e.work_date === r.work_date)
  const now = Date.now()

  return (
    <>
      <PageHead title="Approvals" sub={sub(profile.role)}>
        <Link className="btn" href="/approvals/week"><Icon name="calendar" size={16} /> Team week</Link>
        <Link className="btn" href="/approvals/history"><Icon name="history" size={16} /> Approval history</Link>
      </PageHead>
      <Flash ok={one(sp.ok)} error={one(sp.error)} />
      {assigned.length === 0 ? (
        <Notice kind="warn" title="Nobody is assigned to you as their approver">
          Leave requests and timesheets only reach the approver assigned to each person. Ask the System Administrator to set you as the approver in People Management → Reporting Hierarchy.
        </Notice>
      ) : (
        <p className="muted sm">
          Assigned to you ({assigned.length}): {assigned.map((a) => `${a.full_name} (${roleLabel(a.role)})`).join(', ')}. Only their submitted requests appear here — drafts are not shown.
        </p>
      )}
      {error && <Notice kind="bad">Approvals could not be loaded: {error}</Notice>}
      {revError && <Notice kind="bad">The current version of these requests could not be loaded ({revError}). Decisions are disabled until the page loads correctly — refresh to try again.</Notice>}
      {clashError && <Notice kind="warn">Team-clash information could not be loaded ({clashError}). Check team availability before deciding.</Notice>}
      {entriesError && <Notice kind="bad">The time entries could not be loaded ({entriesError}). Timesheets cannot be decided until they load — refresh to try again.</Notice>}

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
          <div className="card flush approval-queue">
            {leave.map((r) => {
              const cur = leaveRev.get(r.request_id)
              const type = cur?.type ?? r.leave_type
              const half = cur?.half ?? r.half
              return (
                <QueueItem
                  key={r.request_id}
                  label={`Leave request from ${r.owner_name}`}
                  open={leave.length === 1}
                  summary={
                    <>
                      <Person name={r.owner_name} sub={[r.owner_position ?? roleLabel(r.owner_role), r.owner_department].filter(Boolean).join(' · ')} />
                      <span className="appr-request-facts">
                        <strong>{type ? LEAVE_LABEL[type] : '—'}</strong>
                        <span className="muted xs">{fmtRange((cur?.start_date ?? r.start_date) as string, (cur?.end_date ?? r.end_date) as string)}{half && half !== 'none' ? ` (${half === 'AM' ? 'morning' : 'afternoon'})` : ''}</span>
                      </span>
                      <span className="row appr-status"><RouteTag r={r} /><Badge label="Pending" tone="amber" /></span>
                    </>
                  }
                >
                  <KV
                    items={[
                      ['Working days', <>{n1(Number(cur?.days ?? r.days ?? 0))} <span className="muted xs">(the requester&apos;s working schedule and holidays)</span></>],
                      ['Reason', (cur?.reason ?? r.reason) || <span className="muted">—</span>],
                      ['Submitted', r.last_submitted_at && r.last_submitted_at !== r.submitted_at
                        ? <>{fmtDateTime(r.last_submitted_at, org.timezone)} <span className="muted xs">(resubmitted)</span></>
                        : r.submitted_at ? fmtDateTime(r.submitted_at, org.timezone) : '—'],
                    ]}
                  />
                  {clashesOf.has(r.request_id) && <ClashWarning list={clashesOf.get(r.request_id)!} />}
                  {cur && cur.status === 'pending' ? (
                    <form action={decideLeave} className="decide">
                      <input type="hidden" name="id" value={r.request_id} />
                      {/* the version on screen: a decision is refused if the requester edited it since (update 0011) */}
                      <input type="hidden" name="revision" value={cur.revision} />
                      <DecisionControls uid={r.request_id} what="leave request" who={r.owner_name} />
                    </form>
                  ) : (
                    <Notice kind="info">This request changed while the page was loading. Refresh to review the current version.</Notice>
                  )}
                </QueueItem>
              )
            })}
          </div>
        ))}

      {tab === 'timesheets' &&
        (sheets.length === 0 ? (
          <section className="card"><Empty title="No timesheets waiting" icon="check">Submitted daily timesheets that need your review will appear here.</Empty></section>
        ) : (
          <div className="card flush approval-queue">
            {sheets.map((r) => {
              const list = entriesOf(r)
              const total = list.reduce((s, e) => s + entryMinutes(e), 0)
              const stillEditable = !!r.edit_until && new Date(r.edit_until).getTime() > now
              return (
                <QueueItem
                  key={r.request_id}
                  label={`Timesheet from ${r.owner_name} for ${r.work_date}`}
                  open={sheets.length === 1}
                  summary={
                    <>
                      <Person name={r.owner_name} sub={fmtDateLong(r.work_date as string)} />
                      <span className="hours">{fmtMinutes(total)}</span>
                      <span className="row appr-status">
                        <RouteTag r={r} />
                        <Badge label={r.resubmissions > 0 ? 'Resubmitted' : 'Pending'} tone="amber" />
                      </span>
                    </>
                  }
                >
                  <p className="muted sm">
                    Submitted {r.submitted_at ? fmtDateTime(r.submitted_at, org.timezone) : '—'}
                    {r.resubmissions > 0 && r.last_submitted_at ? ` · resubmitted ${fmtDateTime(r.last_submitted_at, org.timezone)}` : ''}
                    {stillEditable && r.edit_until ? ` · the requester can still edit until ${fmtTime(r.edit_until, org.timezone)} (your decision ends that)` : ''}
                  </p>
                  <TableScroll label="Time entries" bordered>
                    <table>
                      <caption className="sr">Time entries</caption>
                      <thead>
                        <tr><th scope="col">Time</th><th scope="col">Project &amp; task</th><th scope="col" className="num">Break</th><th scope="col" className="num">Hours</th></tr>
                      </thead>
                      <tbody>
                        {list.map((e) => (
                          <tr key={e.id}>
                            <td className="nowrap">{hhmm(e.start_time)}–{hhmm(e.end_time)}</td>
                            <td><Tag>{e.project?.code}</Tag> <b>{e.task}</b><div className="muted sm">{e.description}</div>{e.outside_dates_note && <div className="sm"><Badge label="Outside project dates" tone="amber" icon={false} /> <span className="muted">{e.outside_dates_note}</span></div>}</td>
                            <td className="num nowrap">{e.break_min} min</td>
                            <td className="num">{fmtMinutes(entryMinutes(e))}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </TableScroll>
                  {conflictDays.has(`${r.owner_id}|${r.work_date}`) && (
                    <Notice kind="bad">Some of this work overlaps approved leave. It cannot be approved until the conflict is resolved (Conflicts tab) — or use Request changes so the employee can correct the entries.</Notice>
                  )}
                  {sheetRev.has(`${r.owner_id}|${r.work_date}`) && !entriesError ? (
                    <form action={decideTimesheet} className="decide">
                      <input type="hidden" name="user" value={r.owner_id} />
                      <input type="hidden" name="date" value={r.work_date as string} />
                      <input type="hidden" name="revision" value={sheetRev.get(`${r.owner_id}|${r.work_date}`)} />
                      <DecisionControls uid={r.request_id} what="timesheet" who={r.owner_name} />
                    </form>
                  ) : (
                    <Notice kind="info">The current version of this timesheet could not be loaded. Refresh to review it.</Notice>
                  )}
                </QueueItem>
              )
            })}
          </div>
        ))}

      {tab === 'cancellations' &&
        (cancellations.length === 0 ? (
          <section className="card"><Empty title="No cancellation requests" icon="check">Requests to cancel already-approved leave will appear here.</Empty></section>
        ) : (
          <div className="card flush approval-queue">
            {cancellations.map((c) => (
              <QueueItem
                key={c.id}
                label={`Cancellation request from ${c.requester?.full_name ?? 'employee'}`}
                open={cancellations.length === 1}
                summary={
                  <>
                    <Person name={c.requester?.full_name ?? '—'} sub={[c.requester?.position ?? (c.requester ? roleLabel(c.requester.role) : ''), c.requester?.department].filter(Boolean).join(' · ')} />
                    <span className="appr-request-facts">
                      {c.leave ? <><strong>{LEAVE_LABEL[c.leave.type]}</strong><span className="muted xs">{fmtRange(c.leave.start_date, c.leave.end_date)}{c.leave.half !== 'none' ? ` (${c.leave.half === 'AM' ? 'morning' : 'afternoon'})` : ''}</span></> : '—'}
                    </span>
                    <span className="appr-status"><Badge label="Cancellation requested" tone="amber" /></span>
                  </>
                }
              >
                <KV
                  items={[
                    ['Reason for cancelling', c.request_reason || <span className="muted">—</span>],
                    ['Requested', fmtDateTime(c.created_at, org.timezone)],
                  ]}
                />
                <form action={decideCancellation} className="decide">
                  <input type="hidden" name="id" value={c.id} />
                  <div className="fld">
                    <label htmlFor={`cxn-${c.id}`}>Decision comment</label>
                    <textarea id={`cxn-${c.id}`} name="note" rows={2} maxLength={500} aria-describedby={`cxn-${c.id}-hint`} />
                    <span className="hint" id={`cxn-${c.id}-hint`}>Required when refusing. The employee will see this.</span>
                  </div>
                  <div className="row decide-row">
                    <ConfirmButton name="decision" value="approved" className="btn success" title="Approve this cancellation?" message={<p>The approved leave for {c.requester?.full_name ?? 'this employee'} will be cancelled and its balance and absence records released. This is recorded in the leave history.</p>} confirmLabel="Approve cancellation">Approve cancellation</ConfirmButton>
                    <ConfirmButton name="decision" value="rejected" className="btn danger" confirmClassName="btn danger-solid" title="Refuse this cancellation?" message={<p>The leave stays approved. Your comment is sent to {c.requester?.full_name ?? 'the employee'}.</p>} confirmLabel="Refuse" requireField="note" requireMessage="Add a comment explaining why.">Refuse</ConfirmButton>
                  </div>
                </form>
              </QueueItem>
            ))}
          </div>
        ))}

      {tab === 'conflicts' &&
        (conflicts.length === 0 ? (
          <section className="card"><Empty title="No open conflicts" icon="check">When someone has logged work on a day they also have approved leave, it appears here for you to resolve.</Empty></section>
        ) : (
          <div className="card flush approval-queue">
            {conflicts.map((c) => (
              <QueueItem
                key={c.id}
                label={`Conflict for ${c.owner?.full_name ?? 'employee'} on ${c.work_date}`}
                open={conflicts.length === 1}
                summary={
                  <>
                    <Person name={c.owner?.full_name ?? '—'} sub={[c.owner?.position ?? (c.owner ? roleLabel(c.owner.role) : ''), c.owner?.department].filter(Boolean).join(' · ')} />
                    <span className="appr-request-facts">{fmtDateLong(c.work_date)}</span>
                    <span className="appr-status"><Badge label="Work/leave conflict" tone="red" /></span>
                  </>
                }
              >
                <KV
                  items={[
                    ['Approved leave', c.leave ? <>{LEAVE_LABEL[c.leave.type]} · {fmtRange(c.leave.start_date, c.leave.end_date)}</> : '—'],
                  ]}
                />
                <Notice kind="info">The employee logged work during approved leave. Nothing is deleted. Either ask the employee to correct the timesheet (Request changes on the timesheet) and then mark it corrected, or record an explicit exception with &ldquo;Accept as-is&rdquo;. &ldquo;Corrected&rdquo; is only accepted once the logged work no longer overlaps the leave.</Notice>
                <form action={resolveConflict} className="decide">
                  <input type="hidden" name="id" value={c.id} />
                  <div className="fld">
                    <label htmlFor={`cfa-${c.id}`}>How was this resolved?</label>
                    <select id={`cfa-${c.id}`} name="action" defaultValue="accepted">
                      <option value="accepted">Accept as-is — explicit exception (the logged work stands alongside the leave)</option>
                      <option value="timesheet_corrected">The timesheet has been corrected (checked: no overlap remains)</option>
                      <option value="other">Other — the overlap no longer exists (explain below)</option>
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
              </QueueItem>
            ))}
          </div>
        ))}
    </>
  )
}
