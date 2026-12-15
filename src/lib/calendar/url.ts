import { isIP } from 'node:net'

/** Turn what a person pasted into an https address, or say why it cannot be used. */
export function cleanCalendarUrl(input: string): { ok: true; url: string } | { ok: false; error: string } {
  let raw = input.trim()
  if (/^webcal:\/\//i.test(raw)) raw = 'https://' + raw.slice('webcal://'.length)
  if (raw.length > 2000) return { ok: false, error: 'That address is too long.' }
  let u: URL
  try { u = new URL(raw) } catch { return { ok: false, error: 'That does not look like a web address. Paste the private iCal address of your calendar.' } }
  if (u.protocol !== 'https:') return { ok: false, error: 'The address must start with https:// (or webcal://).' }
  if (u.username || u.password) return { ok: false, error: 'The address must not contain a user name or password.' }
  if (u.port && u.port !== '443') return { ok: false, error: 'Only the standard https port is allowed.' }
  if (isBlockedHost(u.hostname)) return { ok: false, error: 'That address points to a private or internal place and cannot be used.' }
  return { ok: true, url: u.toString() }
}

/** Private, loopback, link-local and similar addresses must never be fetched by the server. */
export function isBlockedAddress(ip: string): boolean {
  const v = isIP(ip)
  if (v === 4) {
    const [a, b] = ip.split('.').map(Number)
    return a === 0 || a === 10 || a === 127 || (a === 100 && b >= 64 && b <= 127) || (a === 169 && b === 254) || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) || (a === 192 && b === 0) || (a === 198 && (b === 18 || b === 19)) || a >= 224
  }
  if (v === 6) {
    const x = ip.toLowerCase()
    if (x === '::' || x === '::1') return true
    const mapped = x.match(/^::ffff:(\d+\.\d+\.\d+\.\d+)$/)
    if (mapped) return isBlockedAddress(mapped[1])
    return /^(fc|fd|fe[89ab])/.test(x) || x.startsWith('ff')
  }
  return true
}

export function isBlockedHost(host: string): boolean {
  const h = host.toLowerCase().replace(/^\[|\]$/g, '')
  if (h === 'localhost' || h.endsWith('.localhost') || h.endsWith('.local') || h.endsWith('.internal') || !h.includes('.') && !h.includes(':')) return true
  return isIP(h) ? isBlockedAddress(h) : false
}
