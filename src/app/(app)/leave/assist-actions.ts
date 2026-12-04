'use server'

import { requireContext } from '@/lib/auth'
import { addDays } from '@/lib/dates'
import { parseLeaveRequest, type Answers, type DatedEvent, type ParseResult } from '@/lib/leave-assist/parse'
import type { LeaveBalanceRow, LeaveType } from '@/lib/types'

const ANSWER_KEYS = ['startDate', 'duration', 'leaveType', 'half', 'event'] as const

/**
 * Leave assistant: reads a plain-language request and returns exact dates,
 * a question, or a refusal. It SAVES NOTHING — the result only pre-fills the
 * normal leave form, which the employee reviews and submits with saveLeave.
 *
 * Everything the parser relies on comes from the server for the logged-in user:
 * today (company time zone), company holidays, their leave balance and the
 * deadlines of their own projects. Nothing is taken from the browser except the text.
 */
export async function interpretLeave(text: string, rawAnswers: Record<string, string> = {}): Promise<ParseResult | { kind: 'error'; message: string }> {
  const { supabase, profile, today } = await requireContext()

  const clean = typeof text === 'string' ? text.trim() : ''
  if (!clean) return { kind: 'error', message: 'Describe the leave you need, for example "annual leave next Friday".' }
  if (clean.length > 300) return { kind: 'error', message: 'Please keep the description under 300 characters.' }

  const answers: Answers = {}
  for (const k of ANSWER_KEYS) {
    const v = rawAnswers?.[k]
    if (typeof v === 'string' && v.length <= 40) answers[k] = v
  }

  const year = Number(today.slice(0, 4))
  const [holRes, balRes, nextBalRes, memberRes, pmRes] = await Promise.all([
    supabase.from('holidays').select('holiday_date').gte('holiday_date', today).lte('holiday_date', addDays(today, 400)),
    supabase.rpc('leave_balance', { p_user: profile.id, p_year: year }),
    // requests after New Year use next year's balance
    supabase.rpc('leave_balance', { p_user: profile.id, p_year: year + 1 }),
    supabase
      .from('project_members')
      .select('project:projects!project_id(id, code, name, deadline, status)')
      .eq('employee_id', profile.id)
      .eq('active', true),
    supabase.from('projects').select('id, code, name, deadline, status').eq('pm_id', profile.id),
  ])

  const holidays = new Set<string>(((holRes.data ?? []) as { holiday_date: string }[]).map((h) => h.holiday_date))

  type P = { id: string; code: string; name: string; deadline: string | null; status: string }
  const projects = new Map<string, P>()
  for (const row of (memberRes.data ?? []) as unknown as { project: P | P[] | null }[]) {
    const p = Array.isArray(row.project) ? row.project[0] : row.project
    if (p) projects.set(p.id, p)
  }
  for (const p of (pmRes.data ?? []) as P[]) projects.set(p.id, p)
  const events: DatedEvent[] = Array.from(projects.values())
    .filter((p) => p.status === 'active' && p.deadline && p.deadline >= today)
    .map((p) => ({ id: p.id, code: p.code, name: p.name, date: p.deadline as string }))
    .sort((a, b) => a.date.localeCompare(b.date))

  const toBalance = (rows: LeaveBalanceRow[] | null) => {
    const out: Partial<Record<LeaveType, number | null>> = {}
    for (const b of rows ?? []) out[b.type] = b.remaining
    return out
  }
  const thisYear = toBalance(balRes.data as LeaveBalanceRow[] | null)
  const nextYear = toBalance(nextBalRes.data as LeaveBalanceRow[] | null)

  const result = parseLeaveRequest(clean, { today, holidays, events, balance: thisYear }, answers)

  // A request that starts next year is checked against next year's balance instead.
  if (result.kind !== 'clarify' && Object.keys(nextYear).length > 0) {
    const startsNextYear = result.kind === 'confirm' && Number(result.draft.start_date.slice(0, 4)) > year
    if (startsNextYear || result.kind === 'reject') {
      const again = parseLeaveRequest(clean, { today, holidays, events, balance: nextYear }, answers)
      if (again.kind === 'confirm' && Number(again.draft.start_date.slice(0, 4)) > year) return again
    }
  }
  return result
}
