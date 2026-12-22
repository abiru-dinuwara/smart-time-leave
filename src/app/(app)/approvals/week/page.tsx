import { ApprovalNav } from '../ApprovalNav'
import Link from 'next/link'
import { requireApprover } from '@/lib/access/auth'
import { Avatar, Badge, Card, Empty, Flash, Notice, PageHead, Stat, TableScroll, one, type SP } from '@/components/ui'
import { Icon } from '@/components/Icon'
import ConfirmButton from '@/components/ConfirmButton'
import { addDays, entryMinutes, fmtDate, fmtMinutes, fmtRange, hhmm, isIsoDate, mondayOf, n1 } from '@/lib/shared/dates'
import { ENTRY_STATUS_LABEL, LEAVE_LABEL, roleLabel, rolesApprovedBy, type EntryStatus, type LeaveType } from '@/lib/shared/types'
import { approveSelected } from './actions'

export const metadata = { title: 'Team Week' }

const MAX_PEOPLE = 60
const day = (iso: string) => fmtDate(iso, { weekday: 'short', day: 'numeric', month: 'short' })

type Person = { id: string; full_name: string; position: string | null; role: string; department: string | null; tracks_time: boolean }
type PDay = { work_date: string; working_minutes: number; leave_minutes: number; holiday: string | null; non_working: boolean; full_leave: boolean }
type Sheet = { user_id: string; work_date: string; status: EntryStatus; revision: number; last_submitted_at: string | null; edit_until: string | null }
type Entry = { user_id: string; work_date: string; start_time: string; end_time: string; break_min: number; task: string; description: string; outside_dates_note: string | null; project: { code: string; name: string } | { code: string; name: string }[] | null }
type Leave = { id: string; user_id: string; revision: number; type: LeaveType; start_date: string; end_date: string; half: 'none' | 'AM' | 'PM'; days: number; reason: string | null; status: 'pending' | 'approved' }

/**
 * Team Week (update 0015): for one week, each assigned person's scheduled time, logged
 * time, timesheet status and leave side by side. The approver reviews it, ticks what is
 * right and approves those items together. Rejecting or requesting changes stays on the
 * Approvals page, where a comment can be written for each request.
 */
export default async function TeamWeekPage({ searchParams }: { searchParams: SP }) {
  const { supabase, profile, today } = await requireApprover()
  const sp = await searchParams
  const week = mondayOf(isIsoDate(one(sp.week) ?? '') ? (one(sp.week) as string) : today)
  const end = addDays(week, 6)
  const dates = Array.from({ length: 7 }, (_, i) => addDays(week, i))

  const { data: pData, error: pErr } = await supabase
    .from('profiles')
    .select('id, full_name, position, role, department, tracks_time')
    .eq('manager_id', profile.id)
    .eq('active', true)
    .in('role', rolesApprovedBy(profile.role))
    .order('full_name')
    .limit(MAX_PEOPLE)
  const people = (pData ?? []) as Person[]
  const ids = people.map((p) => p.id)

  // Timesheet revisions are read BEFORE the entries (as on the Approvals page): if the employee
  // edits in between, the approver sees newer entries with an older revision and the database
  // refuses the decision instead of approving something unseen.
  const sheetRes = ids.length
    ? await supabase.from('daily_timesheets').select('user_id, work_date, status, revision, last_submitted_at, edit_until').in('user_id', ids).gte('work_date', week).lte('work_date', end)
    : { data: [], error: null }
  const [entRes, leaveRes, confRes, cancelRes, ...dayRes] = await Promise.all([
    ids.length
      ? supabase.from('time_entries').select('user_id, work_date, start_time, end_time, break_min, task, description, outside_dates_note, project:projects(code,name)').in('user_id', ids).gte('work_date', week).lte('work_date', end).order('start_time')
      : Promise.resolve({ data: [], error: null }),
    ids.length
      ? supabase.from('leave_requests').select('id, user_id, revision, type, start_date, end_date, half, days, reason, status').in('user_id', ids).in('status', ['pending', 'approved']).lte('start_date', end).gte('end_date', week).order('start_date')
      : Promise.resolve({ data: [], error: null }),
    ids.length
      ? supabase.from('time_leave_conflicts').select('user_id, work_date').in('user_id', ids).eq('status', 'open').gte('work_date', week).lte('work_date', end)
      : Promise.resolve({ data: [], error: null }),
    ids.length
      ? supabase.from('leave_cancellation_requests').select('id', { count: 'exact', head: true }).in('requested_by', ids).eq('status', 'pending')
      : Promise.resolve({ count: 0, error: null }),
    ...people.map((p) => supabase.rpc('person_days', { p_user: p.id, p_from: week, p_to: end })),
  ])
  const loadError = Boolean(pErr || sheetRes.error || entRes.error || leaveRes.error || confRes.error || dayRes.some((r) => r.error))

  const sheets = new Map<string, Sheet>()
  for (const s of (sheetRes.data ?? []) as Sheet[]) sheets.set(`${s.user_id}|${s.work_date}`, s)
  const entries = new Map<string, Entry[]>()
  for (const e of (entRes.data ?? []) as unknown as Entry[]) {
    const k = `${e.user_id}|${e.work_date}`
    entries.set(k, [...(entries.get(k) ?? []), e])
  }
  const leaves = (leaveRes.data ?? []) as Leave[]
  const conflicts = new Set(((confRes.data ?? []) as { user_id: string; work_date: string }[]).map((c) => `${c.user_id}|${c.work_date}`))
  const pdays = new Map<string, PDay>()
  people.forEach((p, i) => {
    for (const d of (dayRes[i]?.data ?? []) as PDay[]) pdays.set(`${p.id}|${d.work_date}`, d)
  })
  const cancellations = cancelRes.count ?? 0

  const logged = (k: string) => (entries.get(k) ?? []).reduce((s, e) => s + entryMinutes(e), 0)
  const leaveOn = (uid: string, d: string) => leaves.filter((l) => l.user_id === uid && l.start_date <= d && l.end_date >= d)

  let waiting = 0
  let totalLogged = 0
  let awayPeople = 0
  for (const p of people) {
    let away = false
    for (const d of dates) {
      const k = `${p.id}|${d}`
      totalLogged += logged(k)
      if (sheets.get(k)?.status === 'submitted') waiting++
      if (pdays.get(k)?.full_leave) away = true
    }
    if (away) awayPeople++
    waiting += leaves.filter((l) => l.user_id === p.id && l.status === 'pending').length
  }

  return (
    <>
      <PageHead title="Team Week" sub={`Time and leave of the people assigned to you, ${fmtRange(week, end)}. Review each person, tick what is right and approve it together.`}>
        <Link className="btn s" href={`/approvals/week?week=${addDays(week, -7)}`}><Icon name="left" size={14} /> Previous week</Link>
        {week !== mondayOf(today) && <Link className="btn s" href="/approvals/week">This week</Link>}
        <Link className="btn s" href={`/approvals/week?week=${addDays(week, 7)}`}>Next week <Icon name="right" size={14} /></Link>
      </PageHead>
      <ApprovalNav current="week"/>
      <Flash ok={one(sp.ok)} error={one(sp.error)} />
      {loadError && <Notice kind="bad">Some information could not be loaded. Refresh the page before approving anything.</Notice>}

      {people.length === 0 ? (
        <div className="card">
          <Empty title="Nobody is assigned to you yet" icon="users">
            People appear here once the System Administrator assigns them to you as their approver in People Management → Reporting Hierarchy.
          </Empty>
        </div>
      ) : (
        <>
          <div className="stats">
            <Stat label="People" value={people.length} icon="users" />
            <Stat label="Waiting for you" value={waiting} sub="timesheet days and leave this week" tone={waiting ? 'warn' : undefined} icon="hourglass" />
            <Stat label="Hours logged" value={n1(totalLogged / 60)} sub="by your team this week" icon="clock" />
            <Stat label="Away" value={awayPeople} sub="people with a full day of leave" icon="leave" />
          </div>
          {cancellations > 0 && (
            <Notice kind="warn">{cancellations} leave cancellation request{cancellations === 1 ? '' : 's'} also wait{cancellations === 1 ? 's' : ''} for you. <Link href="/approvals?tab=cancellations">Open Cancellations</Link></Notice>
          )}
          <Notice kind="info">
            Ticking an item and clicking <b>Approve selected</b> approves exactly the version shown here. To reject or request changes, use <Link href="/approvals">Approvals</Link>, where you can write a comment.
          </Notice>

          <form action={approveSelected}>
            <input type="hidden" name="week" value={week} />
            {people.map((p) => {
              const pend = dates.filter((d) => sheets.get(`${p.id}|${d}`)?.status === 'submitted')
              const pendLeave = leaves.filter((l) => l.user_id === p.id && l.status === 'pending')
              const sched = dates.reduce((s, d) => s + Math.max(0, (pdays.get(`${p.id}|${d}`)?.working_minutes ?? 0) - (pdays.get(`${p.id}|${d}`)?.leave_minutes ?? 0)), 0)
              const done = dates.reduce((s, d) => s + logged(`${p.id}|${d}`), 0)
              const n = pend.length + pendLeave.length
              return (
                <Card
                  key={p.id}
                  title={<span className="row"><Avatar name={p.full_name} /><span><b>{p.full_name}</b><span className="muted xs" style={{ display: 'block' }}>{p.position ?? roleLabel(p.role)}{p.department ? ` · ${p.department}` : ''}</span></span></span>}
                  action={<span className="row tight">{n > 0 ? <Badge label={`${n} waiting`} tone="amber" /> : <Badge label="Nothing waiting" tone="gray" />}<span className="sm nowrap">{p.tracks_time ? `${n1(done / 60)} h of ${n1(sched / 60)} h` : 'Leave only'}</span></span>}
                >
                  <TableScroll label={`${p.full_name}, week of ${day(week)}`}>
                    <table>
                      <thead><tr><th>Day</th><th className="num">Target</th>{p.tracks_time && <th className="num">Logged</th>}{p.tracks_time && <th>Timesheet</th>}<th>Leave / day</th></tr></thead>
                      <tbody>
                        {dates.map((d) => {
                          const k = `${p.id}|${d}`
                          const pd = pdays.get(k)
                          const s = sheets.get(k)
                          const target = Math.max(0, (pd?.working_minutes ?? 0) - (pd?.leave_minutes ?? 0))
                          const ls = leaveOn(p.id, d)
                          return (
                            <tr key={d}>
                              <td className="nowrap">{day(d)}{d === today && <span className="muted xs"> · today</span>}</td>
                              <td className="num">{pd && pd.working_minutes > 0 ? fmtMinutes(target) : <span className="muted">—</span>}</td>
                              {p.tracks_time && <td className="num">{logged(k) ? fmtMinutes(logged(k)) : <span className="muted">—</span>}</td>}
                              {p.tracks_time && (
                                <td className="nowrap">
                                  {s ? <Badge label={ENTRY_STATUS_LABEL[s.status][0]} tone={ENTRY_STATUS_LABEL[s.status][1]} /> : pd && pd.working_minutes > 0 && d <= today ? <span className="muted sm">Not submitted</span> : <span className="muted">—</span>}
                                  {conflicts.has(k) && <> <Badge label="Conflict" tone="red" /></>}
                                </td>
                              )}
                              <td className="sm">
                                {pd?.holiday ? <Badge label={pd.holiday} tone="blue" icon={false} /> : pd?.non_working ? <span className="muted">Non-working day</span> : null}
                                {ls.map((l) => (
                                  <span key={l.id} style={{ marginLeft: 4 }}>
                                    <Badge label={`${LEAVE_LABEL[l.type]}${l.half !== 'none' ? ` (${l.half === 'AM' ? 'morning' : 'afternoon'})` : ''} · ${l.status === 'approved' ? 'approved' : 'pending'}`} tone={l.status === 'approved' ? 'green' : 'amber'} icon={false} />
                                  </span>
                                ))}
                              </td>
                            </tr>
                          )
                        })}
                      </tbody>
                    </table>
                  </TableScroll>

                  {n > 0 && (
                    <fieldset style={{ border: 0, padding: 0, marginTop: 12 }}>
                      <legend className="sm"><b>Waiting for your decision</b> <span className="muted">— tick what you have reviewed</span></legend>
                      {pend.map((d) => {
                        const k = `${p.id}|${d}`
                        const s = sheets.get(k)!
                        const blocked = conflicts.has(k)
                        const es = entries.get(k) ?? []
                        return (
                          <div key={k} className="card" style={{ marginTop: 8, padding: 12 }}>
                            <label className="row" style={{ alignItems: 'flex-start', gap: 8 }}>
                              <input type="checkbox" name="item" value={`ts|${p.id}|${d}|${s.revision}`} disabled={blocked} style={{ marginTop: 4 }} />
                              <span className="grow">
                                <b>Timesheet {day(d)}</b> · {fmtMinutes(logged(k))} · {es.length} entr{es.length === 1 ? 'y' : 'ies'}
                                {blocked && <span className="xs" style={{ display: 'block', color: 'var(--err)' }}>Has an open work/leave conflict — resolve it on Approvals → Conflicts first.</span>}
                                <span style={{ display: 'block' }}>
                                  {es.map((e, i) => {
                                    const pr = Array.isArray(e.project) ? e.project[0] : e.project
                                    return (
                                      <span key={i} className="xs muted" style={{ display: 'block' }}>
                                        {hhmm(e.start_time)}–{hhmm(e.end_time)}{e.break_min ? ` (−${e.break_min} min)` : ''} · <b>{pr?.code ?? '?'}</b> {e.task} — {e.description}
                                        {e.outside_dates_note && <> · <span style={{ color: 'var(--warn)' }}>outside project dates: {e.outside_dates_note}</span></>}
                                      </span>
                                    )
                                  })}
                                </span>
                              </span>
                            </label>
                            <input type="hidden" name="label" value={`ts|${p.id}|${d}::${p.full_name} — timesheet ${day(d)}`} />
                          </div>
                        )
                      })}
                      {pendLeave.map((l) => (
                        <div key={l.id} className="card" style={{ marginTop: 8, padding: 12 }}>
                          <label className="row" style={{ alignItems: 'flex-start', gap: 8 }}>
                            <input type="checkbox" name="item" value={`lv|${l.id}|${l.revision}`} style={{ marginTop: 4 }} />
                            <span className="grow">
                              <b>{LEAVE_LABEL[l.type]}</b> {fmtRange(l.start_date, l.end_date)}{l.half !== 'none' ? ` (${l.half === 'AM' ? 'morning' : 'afternoon'})` : ''} · {n1(Number(l.days))} working day{Number(l.days) === 1 ? '' : 's'}
                              {l.reason && <span className="xs muted" style={{ display: 'block' }}>Reason: {l.reason}</span>}
                              {(l.start_date < week || l.end_date > end) && <span className="xs muted" style={{ display: 'block' }}>Part of this leave falls outside this week.</span>}
                            </span>
                          </label>
                          <input type="hidden" name="label" value={`lv|${l.id}::${p.full_name} — ${LEAVE_LABEL[l.type]} ${fmtRange(l.start_date, l.end_date)}`} />
                        </div>
                      ))}
                    </fieldset>
                  )}
                </Card>
              )
            })}

            {waiting > 0 && (
              <div className="card row" style={{ position: 'sticky', bottom: 12, justifyContent: 'space-between', zIndex: 2 }}>
                <span className="sm">Only ticked items are approved. Each requester is notified.</span>
                <ConfirmButton
                  className="btn primary"
                  title="Approve the ticked items?"
                  message="Each ticked timesheet day and leave request is approved exactly as shown on this page. Anything the requester changed since you opened the page is not approved."
                  confirmLabel="Approve selected"
                >
                  <Icon name="check" size={15} /> Approve selected
                </ConfirmButton>
              </div>
            )}
          </form>
        </>
      )}
    </>
  )
}
