import 'server-only'
import { lookup } from 'node:dns/promises'
import { isIP } from 'node:net'
import { cleanCalendarUrl, isBlockedAddress } from './url'

export const MAX_ICS_BYTES = 3 * 1024 * 1024
const TIMEOUT_MS = 8000
const MAX_REDIRECTS = 3

async function assertPublic(host: string) {
  const h = host.replace(/^\[|\]$/g, '')
  if (isIP(h)) { if (isBlockedAddress(h)) throw new Error('blocked'); return }
  const all = await lookup(h, { all: true })
  if (!all.length || all.some((a) => isBlockedAddress(a.address))) throw new Error('blocked')
}

/** Download the calendar text. Never follows a redirect to a private place; size and time are capped. */
export async function downloadCalendar(url: string): Promise<{ ok: true; text: string } | { ok: false; error: string }> {
  try {
    let current = url
    for (let hop = 0; hop <= MAX_REDIRECTS; hop++) {
      const checked = cleanCalendarUrl(current)
      if (!checked.ok) return { ok: false, error: 'The calendar address redirected somewhere that is not allowed.' }
      await assertPublic(new URL(checked.url).hostname)
      const res = await fetch(checked.url, {
        redirect: 'manual',
        signal: AbortSignal.timeout(TIMEOUT_MS),
        headers: { Accept: 'text/calendar, text/plain;q=0.8, */*;q=0.1', 'User-Agent': 'SmartTimeLeave-calendar-reader' },
        cache: 'no-store',
      })
      if (res.status >= 300 && res.status < 400) {
        const loc = res.headers.get('location')
        if (!loc) break
        current = new URL(loc, checked.url).toString()
        continue
      }
      if (res.status === 401 || res.status === 403 || res.status === 404 || res.status === 410)
        return { ok: false, error: 'Your calendar did not accept the address. It may have been reset or switched off. Copy the private address again.' }
      if (!res.ok) return { ok: false, error: `The calendar service answered with an error (${res.status}). Try again later.` }
      const len = Number(res.headers.get('content-length') ?? 0)
      if (len > MAX_ICS_BYTES) return { ok: false, error: 'The calendar file is too large.' }
      const reader = res.body?.getReader()
      if (!reader) return { ok: false, error: 'The calendar was empty.' }
      const chunks: Uint8Array[] = []
      let size = 0
      for (;;) {
        const { done, value } = await reader.read()
        if (done) break
        size += value.byteLength
        if (size > MAX_ICS_BYTES) { await reader.cancel(); return { ok: false, error: 'The calendar file is too large.' } }
        chunks.push(value)
      }
      const text = Buffer.concat(chunks).toString('utf8')
      if (!/BEGIN:VCALENDAR/i.test(text)) return { ok: false, error: 'That address did not return a calendar. Use the private iCal (.ics) address.' }
      return { ok: true, text }
    }
    return { ok: false, error: 'The calendar address redirected too many times.' }
  } catch (e) {
    if (e instanceof Error && e.message === 'blocked') return { ok: false, error: 'That address points to a private or internal place and cannot be used.' }
    return { ok: false, error: 'Could not reach your calendar. Check the address and try again.' }
  }
}
