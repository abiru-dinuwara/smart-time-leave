import Link from 'next/link'
import { withWorkspaceView } from '@/lib/priority-tasks'
import { requirePersonalWorkflow } from '@/lib/auth'
import { approverInfo } from '@/lib/routing'
import { Badge, Empty, Flash, Notice, PageHead, Stat, Tabs, Tag, one, type SP } from '@/components/ui'
import { Icon } from '@/components/Icon'
import ConfirmButton from '@/components/ConfirmButton'
import SubmitButton from '@/components/SubmitButton'
import { addDays, entryMinutes, fmtDate, fmtDateLong, fmtDateTime, fmtMinutes, fmtStamp, fmtTime, hhmm, isIsoDate, n1 } from '@/lib/dates'
import { ENTRY_STATUS_LABEL, roleLabel, TIMESHEET_EDIT_WINDOW_MIN, type StoredRole, type DailyTimesheet, type Profile, type Project, type TimeEntry } from '@/lib/types'
import { deleteEntry, submitDay } from './actions'
import MeetingsPanel from './MeetingsPanel'
import SuggestionsPanel from './SuggestionsPanel'
import { jiraConfig } from '@/lib/jira'
import { downloadCalendar } from '@/lib/calendar/fetch'
import { meetingsOn, type Meeting } from '@/lib/calendar/ics'
import Countdown from './Countdown'
import EntryForm from './EntryForm'
import TimesheetHistory from './TimesheetHistory'
import WeekView from './WeekView'

export const metadata = { title: 'My Timesheet' }
// The editing window depends on the current time, so never cache this page.
export const dynamic = 'force-dynamic'

type Entry = TimeEntry & { project: { code: string; name: string } | null }
type Sheet = DailyTimesheet & { reviewer: { full_name: string } | null }

export default async function TimesheetPage({ searchParams }: { searchParams: SP }) {
  // The CEO has no personal timesheet: /timesheet redirects to the dashboard.
  const ctx = await requirePersonalWorkflow()
  const { supabase, profile, org, today } = ctx
  const sp = await searchParams
  const tabParam = one(sp.tab)
  const tab = tabParam === 'history' ? 'history' : tabParam === 'week' ? 'week' : 'today'

  if (!profile.tracks_time) {
    return (
      <>
        <PageHead title="My Timesheet" />
        <Notice>Time tracking is not switched on for your account. Ask the System Administrator if you need it.</Notice>
      </>
    )
  }

  const tabs = (
    <Tabs
      current={tab}
      items={[
        { key: 'today', label: 'Today', href: '/timesheet' },
        { key: 'week', label: 'Week', href: '/timesheet?tab=week' },
        { key: 'history', label: 'History', href: '/timesheet?tab=history' },
      ]}
    />
  )
  if (tab === 'history') {
    return (
      <>
        <PageHead title="My Timesheet" sub="Your previous daily timesheets, their status and the approver's comments." />
        <Flash ok={one(sp.ok)} error={one(sp.error)} />
        {tabs}
        <TimesheetHistory ctx={ctx} sp={sp} />
      </>
    )
  }
  if (tab === 'week') {
    return (
      <>
        <PageHead title="My Timesheet" sub="A working week at a glance: scheduled hours, what you logged, leave and any conflicts." />
        <Flash ok={one(sp.ok)} error={one(sp.error)} />
        {tabs}
        <WeekView ctx={ctx} week={one(sp.week)} />
      </>
    )
  }

  // Earlier days may be opened for corrections or permitted backdating; the database checks edit eligibility.
  // Projects: only active projects I am assigned to (or manage) — the database enforces the same rule.
  const [changesRes, staleRes, projectsRes, approver] = await Promise.all([
    supabase.from('daily_timesheets').select('work_date, review_note').eq('user_id', profile.id).eq('status', 'changes').order('work_date'),
    supabase.from('daily_timesheets').select('id', { count: 'exact', head: true }).eq('user_id', profile.id).eq('status', 'draft').lt('work_date', today),
    supabase.rpc('my_loggable_projects'),
    approverInfo(ctx),
  ])
  const corrections = (changesRes.data ?? []) as { work_date: string; review_note: string | null }[]
  const projects = (projectsRes.data ?? []) as Pick<Project, 'id' | 'code' | 'name'>[]
  /** When editing, keep the entry's own project selectable even if I was unassigned since (history stays editable). */
  const projectsFor = (e: { project_id: string; project: { code: string; name: string } | null }) =>
    projects.some((p) => p.id === e.project_id) || !e.project ? projects : [...projects, { id: e.project_id, code: e.project.code, name: `${e.project.name} (no longer assigned)` }]

  const correctParam = one(sp.correct)
  const dateParam = one(sp.date)
  const correcting = isIsoDate(correctParam) && correctParam !== today && corrections.some((c) => c.work_date === correctParam)
  // A recent working day the employee chose to back-date to (the database decides if it is actually open).
  const backdating = !correcting && isIsoDate(dateParam) && (dateParam as string) < today
  const date = correcting ? (correctParam as string) : backdating ? (dateParam as string) : today
  const selfPath = correcting ? `/timesheet?correct=${date}` : backdating ? `/timesheet?date=${date}` : '/timesheet'
  const editId = one(sp.edit)
  const addEntryHref = withWorkspaceView(selfPath, 'new', 'entry-form')
  const manualRequested = one(sp.new) === '1'
  const suggestionsHref = withWorkspaceView(selfPath, 'suggestions', 'suggestions')

  const [sheetRes, entriesRes, reviewsRes, holRes, leaveRes, openRes, confRes, schedRes] = await Promise.all([
    supabase.from('daily_timesheets').select('id, user_id, work_date, status, submitted_at, last_submitted_at, edit_until, resubmissions, reviewed_by, reviewed_at, review_note, approval_route, created_at, reviewer:profiles!reviewed_by(full_name)').eq('user_id', profile.id).eq('work_date', date).maybeSingle(),
    supabase.from('time_entries').select('*, project:projects(code,name)').eq('user_id', profile.id).eq('work_date', date).order('start_time'),
    supabase.from('timesheet_reviews').select('id, action, note, created_at, actor_role, actor:profiles!actor_id(full_name)').eq('user_id', profile.id).eq('work_date', date).order('created_at', { ascending: false }),
    supabase.from('holidays').select('name').eq('holiday_date', date).maybeSingle(),
    supabase.from('leave_requests').select('id').eq('user_id', profile.id).eq('status', 'approved').lte('start_date', date).gte('end_date', date).limit(1),
    supabase.rpc('timesheet_date_open', { p_user: profile.id, p_date: date }),
    supabase.from('time_leave_conflicts').select('status').eq('user_id', profile.id).eq('work_date', date).eq('status', 'open'),
    supabase.rpc('employee_working_minutes_between', { p_user: profile.id, p_from: date, p_to: date }),
  ])

  const sheet = sheetRes.data as unknown as Sheet | null
  const entries = (entriesRes.data ?? []) as unknown as Entry[]
  const reviews = (reviewsRes.data ?? []) as unknown as { id: string; action: string; note: string; created_at: string; actor_role: StoredRole | null; actor: { full_name: string } | null }[]
  const holiday = (holRes.data as { name: string } | null)?.name
  const onLeave = (leaveRes.data ?? []).length > 0
  const dateOpen = Boolean(openRes.data)
  const openConflict = ((confRes.data ?? []) as { status: string }[]).length > 0

  // No saved timesheet yet is treated as a draft; the edit and submit rules below still apply.
  const status = sheet?.status ?? 'draft'
  const now = Date.now()
  const windowOpen = status === 'submitted' && !sheet?.reviewed_at && !!sheet?.edit_until && new Date(sheet.edit_until).getTime() > now
  // BUG-TS-08: a back-dated day submitted moments ago keeps its 30-minute window, like today.
  const editable = correcting
    ? status === 'changes'
    : backdating
      ? (status === 'draft' && dateOpen) || status === 'changes' || windowOpen
      : status === 'draft' || status === 'changes' || windowOpen
  // Suggestions are the default for an editable day; the manual shortcut opens the entry form instead.
  const showSuggestions = one(sp.suggestions) === '1' || one(sp.meetings) === '1' || (editable && !manualRequested)
  // A day needs at least one entry and a usable approval route before the submit control is enabled.
  const canSubmit = entries.length > 0 && !approver.blocked && ((status === 'draft' && (date === today || (backdating && dateOpen))) || status === 'changes')
  const approverName = approver.approverName ?? (approver.level ? `your ${approver.level}` : 'your approver')
  const total = entries.reduce((s, e) => s + entryMinutes(e), 0)
  // Daily target is the employee's scheduled working minutes for this exact date (0 on a non-working day).
  const target = Number(schedRes.data ?? 0)
  const toForm = (e: Entry) => ({
    id: e.id,
    project_id: e.project_id,
    task: e.task,
    description: e.description,
    start_time: hhmm(e.start_time),
    end_time: hhmm(e.end_time),
    break_min: String(e.break_min),
    outside_dates_note: e.outside_dates_note ?? '',
  })
  const jiraOn = jiraConfig() !== null
  const dateLabel = fmtDate(date, { weekday: 'short', day: 'numeric', month: 'short', year: 'numeric' })

  // Meeting suggestions (update 0016): only while the day can be edited. A missing table (update not
  // applied yet) simply hides the panel; the calendar is only read when the person asks for it.
  let meetingsPanel: React.ReactNode = null
  if (editable && !editId && projects.length > 0) {
    const { data: link, error: linkErr } = await supabase.from('calendar_links').select('ics_url').eq('user_id', profile.id).maybeSingle()
    if (!linkErr) {
      let meetings: Meeting[] | undefined
      let meetingsError: string | undefined
      if (link && one(sp.meetings) === '1') {
        const res = await downloadCalendar((link as { ics_url: string }).ics_url)
        if (res.ok) meetings = meetingsOn(res.text, date, org.timezone)
        else meetingsError = res.error
      }
      meetingsPanel = (
        <MeetingsPanel
          connected={!!link}
          meetings={meetings}
          error={meetingsError}
          loadHref={`${selfPath}${selfPath.includes('?') ? '&' : '?'}meetings=1`}
          projects={projects}
          date={date}
          dateLabel={dateLabel}
          returnPath={selfPath}
          existing={entries}
        />
      )
    }
  }
  const editingEntry = editable ? entries.find((entry) => entry.id === editId) : undefined

  return (
    <>
      <PageHead
        className="priority-page-head"
        title="My Timesheet"
        sub={correcting
          ? `Your approver asked for changes to this day. Correct it and resubmit.`
          : backdating
            ? 'Review or enter work for a recent working day your organisation allows for back-dating.'
            : `Review suggested work or add any missing time, then submit once for approval. ${approver.sentence}`}
      >
        {(correcting || backdating) && <Link className="btn" href="/timesheet">← Back to today</Link>}
        {editable && !editId && <>
          <Link className="btn primary" href={suggestionsHref}><Icon name="calendar" size={16}/> Review suggestions</Link>
          <Link className="btn" href={addEntryHref}><Icon name="plus" size={16}/> Add time manually</Link>
        </>}
        <a className="btn" href="#submission-heading"><Icon name="check" size={15}/> {status === 'draft' || status === 'changes' ? 'Review & submit' : 'Review status'}</a>
      </PageHead>

      <Flash ok={one(sp.ok)} error={one(sp.error)} />
      {!correcting && !backdating && tabs}
      {approver.blocked && (status === 'draft' || status === 'changes') && (
        <Notice kind="warn" title="Submission is not available">{approver.sentence} You can still add entries.</Notice>
      )}
      {backdating && !dateOpen && (
        <Notice kind="warn" title="This day can no longer be logged">
          {fmtDateLong(date)} is outside the back-dating window your organisation allows, is not a working day, or has already been reviewed. You can view it, but not change it.
        </Notice>
      )}

      <div className="card day-heading mb">
        <div className="row between">
          <div className="row day-date">
            <span className="surface-icon"><Icon name="calendar" size={20} /></span>
            <div>
              <div className="lab">{correcting ? 'Correcting' : backdating ? 'Back-dated day' : 'Today'}</div>
              <h2>{fmtDateLong(date)}</h2>
            </div>
          </div>
          <div className="row">
            {holiday && <Badge label={`Holiday: ${holiday}`} tone="blue" icon={false} />}
            {onLeave && <Badge label="On approved leave" tone="green" />}
            {openConflict && <Badge label="Work/leave conflict" tone="red" />}
            <Badge label={sheet ? ENTRY_STATUS_LABEL[status][0] : 'Not started'} tone={sheet ? ENTRY_STATUS_LABEL[status][1] : 'gray'} />
          </div>
        </div>
      </div>

      {openConflict && (
        <Notice kind="warn" title="This day has a work/leave conflict">
          You have logged work on {fmtDateLong(date)} but also have approved leave covering part or all of it. Your approver will resolve this; you will be notified of the outcome. New work overlapping the leave cannot be added until it is resolved.
        </Notice>
      )}

      <div className="stats timesheet-stats">
        <Stat label="Hours worked" icon="clock" value={fmtMinutes(total)} sub={`Daily target ${n1(target / 60)}h`} />
        <Stat label="Entries" icon="list" value={entries.length} sub={entries.length === 1 ? 'project / task' : 'projects / tasks'} />
        <Stat
          label="Submitted" icon="check"
          value={sheet?.submitted_at ? fmtTime(sheet.submitted_at, org.timezone) : '—'}
          sub={sheet?.submitted_at ? fmtStamp(sheet.submitted_at, org.timezone) : 'Not submitted yet'}
        />
        <Stat
          label="Editing" icon="hourglass"
          value={windowOpen && sheet?.edit_until ? <Countdown until={sheet.edit_until} /> : editable ? 'Open' : 'Locked'}
          sub={
            windowOpen && sheet?.edit_until
              ? `left · until ${fmtTime(sheet.edit_until, org.timezone)}`
              : status === 'submitted'
                ? 'Editing period ended'
                : status === 'approved' || status === 'rejected'
                  ? `Reviewed by ${sheet?.reviewer?.full_name ?? 'your approver'}`
                  : 'Until you submit'
          }
        />
      </div>

      {!correcting && corrections.length > 0 && (
        <Notice kind="warn">
          <span>
            <b>Changes were requested</b> on{' '}
            {corrections.map((c, i) => (
              <span key={c.work_date}>
                {i > 0 && ', '}
                <Link href={`/timesheet?correct=${c.work_date}`}>{fmtDate(c.work_date)}</Link>
              </span>
            ))}
            . Open the day, correct it and resubmit.
          </span>
        </Notice>
      )}

      {status === 'changes' && sheet?.review_note && (
        <Notice kind="warn">
          <span><b>{sheet.reviewer?.full_name ?? 'Your approver'} asked for changes:</b> {sheet.review_note}</span>
        </Notice>
      )}
      {windowOpen && sheet?.edit_until && (
        <Notice kind="info">
          <span>
            Submitted at {fmtTime(sheet.last_submitted_at ?? sheet.submitted_at ?? sheet.edit_until, org.timezone)}. You can still edit or add entries for{' '}
            {TIMESHEET_EDIT_WINDOW_MIN} minutes after submitting — until <b>{fmtTime(sheet.edit_until, org.timezone)}</b>, or until {approverName} reviews it.
          </span>
        </Notice>
      )}
      {status === 'submitted' && !windowOpen && (
        <Notice kind="info">
          <span>
            The {TIMESHEET_EDIT_WINDOW_MIN}-minute editing period
            {sheet?.edit_until && !sheet.reviewed_at ? ` ended at ${fmtTime(sheet.edit_until, org.timezone)}` : ' has ended'}. Your timesheet can no longer be
            changed and is waiting for review by {approverName}.
          </span>
        </Notice>
      )}
      {(status === 'approved' || status === 'rejected') && (
        <Notice kind={status === 'approved' ? 'ok' : 'bad'}>
          <span>
            {sheet?.reviewer?.full_name ?? 'Your approver'} {status === 'approved' ? 'approved' : 'rejected'} this timesheet
            {sheet?.reviewed_at ? ` on ${fmtDateTime(sheet.reviewed_at, org.timezone)}` : ''}. It can no longer be changed.
            {sheet?.review_note ? ` “${sheet.review_note}”` : ''}
          </span>
        </Notice>
      )}
      {!correcting && (staleRes.count ?? 0) > 0 && (
        <Notice kind="info">
          {staleRes.count} earlier day{staleRes.count === 1 ? ' was' : 's were'} never submitted.{' '}
          {org.timesheet_backdate_days > 0
            ? `Days within your organisation's back-dating window (${org.timesheet_backdate_days} working day${org.timesheet_backdate_days === 1 ? '' : 's'}) can still be opened from the Week tab and submitted; older days are closed.`
            : 'Only today’s timesheet can be submitted, so those days are closed.'}
        </Notice>
      )}

      <div className="timesheet-workspace priority-timesheet-workspace">
      {!editId && <details className="card priority-disclosure time-side" id="suggestions" open={showSuggestions}>
        <summary><span><b>Review suggested work</b><small>Confirm or correct calendar meetings and Jira activity</small></span><Icon name="right" size={17}/></summary>
        <div className="disclosure-content suggestion-content">
        <SuggestionsPanel ctx={ctx} date={date} selfPath={selfPath} editable={editable} sheetStatus={sheet?.status} projects={projects} entries={entries.map((e) => ({ start_time: e.start_time, end_time: e.end_time }))} />

      {meetingsPanel}
      </div>
      </details>}
      <div className="timesheet-flow">
      <section className="card flush entries mb" id="entry-form" aria-labelledby="entries-heading">
        <div className="ch">
          <h2 id="entries-heading">{correcting || backdating ? `Entries for ${fmtDate(date, { weekday: 'short', day: 'numeric', month: 'short' })}` : "Today's entries"}</h2>
          <span className="muted sm">{fmtMinutes(total)} of {n1(target / 60)}h</span>
        </div>
        {one(sp.new) === '1' && !editable && <div className="p"><Notice kind="info">This day is locked. You can review your recorded entries and approval status below.</Notice></div>}
        {editingEntry && (
          <div className="entry-compose entry-edit">
            <h3 className="mb">Edit entry</h3>
            <EntryForm
              projects={projectsFor(editingEntry)}
              dateLabel={dateLabel}
              sheetDate={date !== today ? date : undefined}
              entry={toForm(editingEntry)}
              others={entries.filter((entry) => entry.id !== editingEntry.id)}
              cancelHref={selfPath}
              jira={jiraOn}
            />
          </div>
        )}
        {editable && !editId && (
          <div className="entry-compose entry-priority-compose">
            <details className="form" open={manualRequested}>
              <summary className="btn"><Icon name="plus" size={16} /> Add missing time manually</summary>
              {projects.length === 0 ? (
                <Notice kind="warn" title="You are not assigned to any active project">Ask a project manager to add you to their project team. Only projects you are assigned to can be used in your timesheet.</Notice>
              ) : (
                <EntryForm projects={projects} dateLabel={dateLabel} sheetDate={date !== today ? date : undefined} others={entries} jira={jiraOn} />
              )}
            </details>
          </div>
        )}
        {entries.length === 0 ? (
          <Empty title="Nothing logged yet">Review your suggested work above or add time manually.</Empty>
        ) : (
          <ul className="time-ledger" aria-label="Daily time entries">
            {entries.map((e) => (
              <li key={e.id} className={`time-record${e.id === editingEntry?.id ? ' entry-edit' : ''}`}>
                <div className="time-record-clock"><b><span className="sr">Start: </span>{hhmm(e.start_time)}</b><span aria-hidden="true" className="time-record-line" /><span><span className="sr">End: </span>{hhmm(e.end_time)}</span></div>
                <div className="time-record-description">
                  <div className="row"><Tag>{e.project?.code}</Tag><span className="muted xs">{e.project?.name}</span></div>
                  <div className="t">{e.task || <span className="muted">—</span>}</div>
                  <div className="muted sm">{e.description}</div>
                  {e.outside_dates_note && <div className="sm"><Badge label="Outside project dates" tone="amber" icon={false} /> <span className="muted">{e.outside_dates_note}</span></div>}
                </div>
                <div className="time-record-amount"><strong>{fmtMinutes(entryMinutes(e))}</strong><span className="muted xs">{e.break_min} min break</span></div>
                <div className="time-record-actions">
                      {editable && e.id !== editingEntry?.id && (
                        <>
                          <Link className="btn s" href={`${selfPath}${selfPath.includes('?') ? '&' : '?'}edit=${e.id}`}>Edit</Link>
                          <form action={deleteEntry} className="inline" style={{ marginLeft: 6 }}>
                            <input type="hidden" name="id" value={e.id} />
                            <ConfirmButton
                              className="btn s danger"
                              confirmClassName="btn danger-solid"
                              title="Delete this entry?"
                              message={<p>{e.project?.code} · {e.task} ({hhmm(e.start_time)}–{hhmm(e.end_time)}) will be removed from this timesheet.</p>}
                              confirmLabel="Delete entry"
                            >
                              Delete
                            </ConfirmButton>
                          </form>
                        </>
                      )}

                </div>
              </li>
            ))}
          </ul>
        )}
      </section>

      <section className="card work-summary" aria-labelledby="submission-heading">
        <div className="row between">
          <div>
            <h2 id="submission-heading">Daily total</h2>
            <strong className="summary-total">{fmtMinutes(total)}</strong> <span className="muted sm">of {n1(target / 60)}h</span>
            {sheet?.submitted_at && (
              <div className="muted sm">
                First submitted {fmtStamp(sheet.submitted_at, org.timezone)}
                {sheet.resubmissions > 0 && sheet.last_submitted_at ? ` · resubmitted ${fmtStamp(sheet.last_submitted_at, org.timezone)}` : ''}
              </div>
            )}
          </div>
          {(status === 'draft' || status === 'changes') && (
            <form action={submitDay}>
              {date !== today && <input type="hidden" name="date" value={date} />}
              <SubmitButton disabled={!canSubmit} pendingLabel="Submitting…">
                {status === 'changes' ? 'Resubmit timesheet' : 'Submit daily timesheet'}
              </SubmitButton>
            </form>
          )}
        </div>
        {(status === 'draft' || status === 'changes') && (
          <p className="hint-line" style={{ marginTop: 8 }}>
            {entries.length === 0
              ? 'Confirm a suggestion or add at least one manual entry before submitting.'
              : approver.blocked
                ? approver.sentence
                : `You can submit once per day. It goes to ${approverName}. After submitting you have ${TIMESHEET_EDIT_WINDOW_MIN} minutes to make corrections.`}
          </p>
        )}
        {reviews.length > 0 && (
          <div style={{ marginTop: 14 }}>
            <div className="lab" style={{ marginBottom: 6 }}>Submission &amp; review history</div>
            <ol className="tline">
              {reviews.map((r) => (
                <li key={r.id}>
                  <b>{r.action}</b> by {r.actor?.full_name ?? 'someone'}
                  {r.actor_role && r.action !== 'Submitted' && r.action !== 'Resubmitted' ? ` (${roleLabel(r.actor_role)})` : ''}{' '}
                  <span className="muted xs">· {fmtDateTime(r.created_at, org.timezone)}</span>
                  {r.note && <div className="muted sm">“{r.note}”</div>}
                </li>
              ))}
            </ol>
          </div>
        )}
      </section>
      </div>
      </div>
      {!correcting && !backdating && org.timesheet_backdate_days > 0 && (
        <details className="card priority-disclosure"><summary><span><b>Log a previous working day</b><small>Backdate within your organisation’s rules</small></span><Icon name="right" size={16}/></summary><div className="disclosure-content"><form className="backdate-form" method="get" aria-label="Log a recent working day">
          <div className="grow">
            <label className="lab" htmlFor="bd-date">Log a recent working day</label>
            <p id="bd-hint" className="hint-line">Your organisation allows back-dating up to {org.timesheet_backdate_days} working day{org.timesheet_backdate_days === 1 ? '' : 's'}. Weekends, holidays and reviewed days cannot be chosen.</p>
          </div>
          <div className="row">
            <div className="fld"><input id="bd-date" type="date" name="date" min={addDays(today, -(org.timesheet_backdate_days * 2 + 3))} max={addDays(today, -1)} required aria-describedby="bd-hint" /></div>
            <button className="btn" type="submit">Open day</button>
          </div>
        </form></div></details>
      )}
    </>
  )
}
