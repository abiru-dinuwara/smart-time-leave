import { type NextRequest } from 'next/server'
import { createClient } from '@supabase/supabase-js'
import { getSupabaseConfig } from '@/lib/supabase/config'
import { icsFile, leaveEventTitle, type AllDayEvent } from '@/lib/calendar/events'

export const dynamic = 'force-dynamic'

/**
 * The private calendar feed a person subscribes to in Google Calendar, Outlook or Apple Calendar.
 * No sign-in: the long secret token in the address is the key (update 0017). The database function
 * calendar_feed() returns only that person's own approved / pending leave and the company holidays.
 * A wrong or switched-off token gets an ordinary "not found".
 */
export async function GET(_req: NextRequest, { params }: { params: Promise<{ token: string }> }) {
  const { token: raw } = await params
  const token = raw.replace(/\.ics$/i, '')
  const notFound = () => new Response('Not found', { status: 404, headers: { 'Cache-Control': 'no-store' } })
  if (!/^[0-9a-f]{64}$/.test(token)) return notFound()

  const config = getSupabaseConfig()
  if (!config) return new Response('Not available', { status: 503, headers: { 'Cache-Control': 'no-store' } })
  const anon = createClient(config.url, config.key, { auth: { persistSession: false, autoRefreshToken: false } })
  const { data, error } = await anon.rpc('calendar_feed', { p_token: token })
  if (error) return new Response('Not available', { status: 503, headers: { 'Cache-Control': 'no-store' } })
  const rows = (data ?? []) as { kind: string; uid: string; title: string; start_date: string; end_date: string; status: string; half: 'none' | 'AM' | 'PM' }[]
  if (!rows.some((r) => r.kind === 'ok')) return notFound() // wrong or switched-off token
  const events: AllDayEvent[] = rows.filter((r) => r.kind !== 'ok').map((r) => ({
    uid: r.uid,
    title: r.kind === 'holiday' ? `Holiday: ${r.title}` : leaveEventTitle(r.title, r.half, r.status === 'pending'),
    start: r.start_date,
    end: r.end_date,
    tentative: r.status === 'pending',
  }))
  return new Response(icsFile('My leave and holidays', events), {
    headers: { 'Content-Type': 'text/calendar; charset=utf-8', 'Cache-Control': 'private, max-age=300' },
  })
}
