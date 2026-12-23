'use server'

import { nudgeQueuedPlans } from '@/lib/project-replan-nudge'
import { after } from 'next/server'
import { revalidatePath } from 'next/cache'
import { requireApprover } from '@/lib/auth'
import { UUID_RE } from '@/lib/approval-records'
import { back, friendly } from '@/lib/flash'
import { isIsoDate, mondayOf } from '@/lib/dates'

const MAX_ITEMS = 60

type Item = { kind: 'ts'; user: string; date: string; revision: number } | { kind: 'lv'; id: string; revision: number }

/** "ts|<user>|<date>|<revision>" or "lv|<leave id>|<revision>" — anything else is ignored. */
function parse(raw: string): Item | null {
  const p = raw.split('|')
  const rev = Number(p[p.length - 1])
  if (!Number.isSafeInteger(rev) || rev < 1) return null
  if (p[0] === 'ts' && p.length === 4 && UUID_RE.test(p[1]) && isIsoDate(p[2])) return { kind: 'ts', user: p[1], date: p[2], revision: rev }
  if (p[0] === 'lv' && p.length === 3 && UUID_RE.test(p[1])) return { kind: 'lv', id: p[1], revision: rev }
  return null
}

/**
 * Approve the ticked timesheet days and leave requests of one week, after the approver
 * has reviewed them on the Team Week page. Each item goes through the normal database
 * decision (decide_timesheet_day / decide_leave) with the version the approver saw, so
 * the usual rules all apply: only the assigned approver, never one's own, refused if the
 * requester changed it meanwhile, timesheets with an open work/leave conflict refused.
 * Items that fail are reported by name; the others are still approved.
 */
export async function approveSelected(formData: FormData) {
  const { supabase } = await requireApprover()
  const week = String(formData.get('week') ?? '')
  const path = `/approvals/week${isIsoDate(week) ? `?week=${mondayOf(week)}` : ''}`
  const items = formData.getAll('item').map((v) => parse(String(v))).filter((x): x is Item => x !== null)
  if (items.length === 0) back(path, 'error', 'Tick at least one timesheet day or leave request to approve.')
  if (items.length > MAX_ITEMS) back(path, 'error', `Approve at most ${MAX_ITEMS} items at a time.`)

  const labels = new Map<string, string>()
  for (const raw of formData.getAll('label')) {
    const [key, ...rest] = String(raw).split('::')
    if (key && rest.length) labels.set(key, rest.join('::').slice(0, 120))
  }

  let ok = 0
  let approvedLeave = false
  const failed: string[] = []
  // Process each reviewed item independently so one stale or conflicting request does not undo successful approvals.
  for (const it of items) {
    const key = it.kind === 'ts' ? `ts|${it.user}|${it.date}` : `lv|${it.id}`
    const { error } = it.kind === 'ts'
      ? await supabase.rpc('decide_timesheet_day', { p_user: it.user, p_date: it.date, p_decision: 'approved', p_note: '', p_revision: it.revision })
      : await supabase.rpc('decide_leave', { p_id: it.id, p_decision: 'approved', p_note: '', p_revision: it.revision })
    if (error) failed.push(`${labels.get(key) ?? (it.kind === 'ts' ? `Timesheet ${it.date}` : 'A leave request')}: ${friendly(error.message)}`)
    else { ok++; if (it.kind === 'lv') approvedLeave = true }
  }
  if (ok > 0) nudgeQueuedPlans()
  // Calendar delivery runs after the database decision; a provider failure does not undo an approval.
  if (approvedLeave) after(async () => {
    try {
      const { runLeaveCalendarSync } = await import('@/lib/integrations/google/runtime')
      await runLeaveCalendarSync({ limit: 30 })
    } catch { /* committed approved leave remains queued for the cron retry */ }
  })
  revalidatePath('/', 'layout')
  if (failed.length === 0) back(path, 'ok', `${ok} item${ok === 1 ? '' : 's'} approved. Each requester has been notified.`)
  back(path, 'error', `${ok} approved, ${failed.length} not approved. ${failed.join(' · ')}`)
}
