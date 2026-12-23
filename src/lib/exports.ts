// Shared helpers for the CSV download routes under /exports.
// Every export reads through the signed-in user's own Supabase session, so the
// database decides which rows they may see (RLS and the SECURITY DEFINER export
// functions in update 0015). The role checks here only give a clear message early.

import { getContext, type AppContext } from '@/lib/auth'
import { addDays, isIsoDate } from '@/lib/dates'
import { textResponse } from '@/lib/csv'
import type { AppRole } from '@/lib/types'

export type Guard = { ctx: AppContext } | { res: Response }

/** Signed-in user (optionally one of `roles`). Signed-out → 401, wrong role → 403. */
export async function exportGuard(roles?: AppRole[]): Promise<Guard> {
  // Export routes return HTTP errors rather than redirecting a file download to a page.
  const ctx = await getContext()
  if (!ctx) return { res: textResponse(401, 'Please sign in again, then download the file.') }
  if (roles && !roles.includes(ctx.profile.role)) return { res: textResponse(403, 'Your role cannot download this file.') }
  return { ctx }
}

/** A date range from ?from=&to=, defaulting to `def`, refused when longer than maxDays. */
export function rangeParam(sp: URLSearchParams, def: { from: string; to: string }, maxDays: number): { from: string; to: string } | { error: string } {
  const from = sp.get('from') ?? ''
  const to = sp.get('to') ?? ''
  const f = isIsoDate(from) ? from : def.from
  const t = isIsoDate(to) ? to : def.to
  if (t < f) return { error: 'The "to" date is before the "from" date.' }
  const days = Math.round((Date.parse(t) - Date.parse(f)) / 86_400_000)
  if (days > maxDays) return { error: `Choose a range of at most ${maxDays + 1} days.` }
  return { from: f, to: t }
}

/** The calendar month before `today`, e.g. 2026-11-01 … 2026-11-30. */
export function previousMonth(today: string): { from: string; to: string } {
  const firstThis = `${today.slice(0, 7)}-01`
  const to = addDays(firstThis, -1)
  return { from: `${to.slice(0, 7)}-01`, to }
}

/** This month so far: 1st … today. */
export const monthToDate = (today: string) => ({ from: `${today.slice(0, 7)}-01`, to: today })

export function yearParam(sp: URLSearchParams, today: string): number {
  const y = Number.parseInt(sp.get('year') ?? '', 10)
  const now = Number(today.slice(0, 4))
  return Number.isInteger(y) && y >= now - 10 && y <= now + 1 ? y : now
}

/** A database error as a plain response: missing 0015 functions are named as such. */
export function dbErrorResponse(message: string, fallback: string): Response {
  if (/could not find the function.*schema cache|function .+ does not exist|PGRST202/i.test(message)) {
    return textResponse(503, 'This download needs database update 0015. Ask whoever manages the database to apply supabase/migrations/0015_phase1_exports_reminders_capacity.sql.')
  }
  if (/^Only HR or the CHRO/.test(message)) return textResponse(403, message)
  if (/Not allowed/.test(message)) return textResponse(403, 'You cannot download this file.')
  return textResponse(500, fallback)
}
