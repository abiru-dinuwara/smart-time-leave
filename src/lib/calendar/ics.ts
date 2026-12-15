// Reads an iCalendar (.ics) feed and lists the meetings that fall on one day.
// Pure functions, no network and no database, so they are easy to test.
//
// Supported: normal meetings, UTC / TZID / floating times, daily, weekly and monthly
// repeats (INTERVAL, BYDAY, UNTIL, COUNT), EXDATE, single changed occurrences
// (RECURRENCE-ID), cancelled and "free" events (skipped), all-day events (skipped).
// Not supported (such events are simply not suggested): yearly repeats, RDATE, BYSETPOS.

export interface Meeting {
  title: string
  /** "HH:MM" in the company time zone */
  start: string
  end: string
}

interface Prop { name: string; params: Record<string, string>; value: string }
interface Raw {
  uid: string
  title: string
  start: Prop
  end?: Prop
  duration?: string
  rrule?: Record<string, string>
  exdates: Prop[]
  recurrenceId?: Prop
  cancelled: boolean
  free: boolean
}

const MAX_EVENTS = 5000
const DAY = 86_400_000

// ---------- text ----------
function unescapeText(s: string) {
  return s.replace(/\\n/gi, ' ').replace(/\\([,;\\])/g, '$1').trim()
}

function parseProp(line: string): Prop | null {
  const colon = line.indexOf(':')
  if (colon < 1) return null
  const head = line.slice(0, colon).split(';')
  const params: Record<string, string> = {}
  for (const p of head.slice(1)) {
    const eq = p.indexOf('=')
    if (eq > 0) params[p.slice(0, eq).toUpperCase()] = p.slice(eq + 1).replace(/^"|"$/g, '')
  }
  return { name: head[0].toUpperCase(), params, value: line.slice(colon + 1) }
}

function parseEvents(text: string): Raw[] {
  const lines = text.replace(/\r\n?/g, '\n').replace(/\n[ \t]/g, '').split('\n')
  const out: Raw[] = []
  let cur: Prop[] | null = null
  for (const line of lines) {
    if (line === 'BEGIN:VEVENT') cur = []
    else if (line === 'END:VEVENT') {
      if (cur) {
        const ev = build(cur)
        if (ev) out.push(ev)
        if (out.length >= MAX_EVENTS) break
      }
      cur = null
    } else if (cur) {
      const p = parseProp(line)
      if (p) cur.push(p)
    }
  }
  return out
}

function build(props: Prop[]): Raw | null {
  const get = (n: string) => props.find((p) => p.name === n)
  const start = get('DTSTART')
  if (!start) return null
  const rr = get('RRULE')
  const rrule: Record<string, string> | undefined = rr
    ? Object.fromEntries(rr.value.split(';').map((kv) => { const i = kv.indexOf('='); return [kv.slice(0, i).toUpperCase(), kv.slice(i + 1).toUpperCase()] }))
    : undefined
  return {
    uid: get('UID')?.value ?? '',
    title: unescapeText(get('SUMMARY')?.value ?? '') || 'Meeting',
    start,
    end: get('DTEND'),
    duration: get('DURATION')?.value,
    rrule,
    exdates: props.filter((p) => p.name === 'EXDATE'),
    recurrenceId: get('RECURRENCE-ID'),
    cancelled: (get('STATUS')?.value ?? '').toUpperCase() === 'CANCELLED',
    free: (get('TRANSP')?.value ?? '').toUpperCase() === 'TRANSPARENT',
  }
}

// ---------- time zones ----------
const validTz = (tz: string) => {
  try { new Intl.DateTimeFormat('en-US', { timeZone: tz }); return true } catch { return false }
}

function partsIn(ms: number, tz: string) {
  const f = new Intl.DateTimeFormat('en-CA', { timeZone: tz, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit' })
  const o: Record<string, number> = {}
  for (const p of f.formatToParts(new Date(ms))) if (p.type !== 'literal') o[p.type] = Number(p.value)
  return o as { year: number; month: number; day: number; hour: number; minute: number; second: number }
}

/** UTC milliseconds of a wall-clock time in a given zone. */
function wallToUtc(y: number, mo: number, d: number, h: number, mi: number, s: number, tz: string): number {
  const asUtc = Date.UTC(y, mo - 1, d, h, mi, s)
  const off = (t: number) => { const p = partsIn(t, tz); return Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second) - Math.floor(t / 1000) * 1000 }
  let t = asUtc - off(asUtc)
  t = asUtc - off(t)
  return t
}

interface Moment { ms: number; allDay: boolean; tz: string; y: number; mo: number; d: number; h: number; mi: number; s: number }

function readMoment(p: Prop, companyTz: string): Moment | null {
  const m = /^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?(Z)?)?$/.exec(p.value.trim())
  if (!m) return null
  const [y, mo, d] = [Number(m[1]), Number(m[2]), Number(m[3])]
  if (m[4] === undefined) return { ms: Date.UTC(y, mo - 1, d), allDay: true, tz: companyTz, y, mo, d, h: 0, mi: 0, s: 0 }
  const [h, mi, s] = [Number(m[4]), Number(m[5]), Number(m[6] ?? 0)]
  if (m[7]) return { ms: Date.UTC(y, mo - 1, d, h, mi, s), allDay: false, tz: 'UTC', y, mo, d, h, mi, s }
  const tz = p.params.TZID && validTz(p.params.TZID) ? p.params.TZID : companyTz // unknown (e.g. Windows) names: assume company time
  return { ms: wallToUtc(y, mo, d, h, mi, s, tz), allDay: false, tz, y, mo, d, h, mi, s }
}

function durationMs(v: string): number {
  const m = /^P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$/.exec(v.trim())
  if (!m) return 0
  return ((Number(m[1] ?? 0) * 7 + Number(m[2] ?? 0)) * 86400 + Number(m[3] ?? 0) * 3600 + Number(m[4] ?? 0) * 60 + Number(m[5] ?? 0)) * 1000
}

// ---------- repeats ----------
const WD = ['SU', 'MO', 'TU', 'WE', 'TH', 'FR', 'SA']

/** Does the repeat rule produce an occurrence on this calendar day (in the event's own zone)? */
function ruleHits(rule: Record<string, string>, start: Moment, day: Date): boolean {
  const s = new Date(Date.UTC(start.y, start.mo - 1, start.d))
  const days = Math.round((day.getTime() - s.getTime()) / DAY)
  if (days < 0) return false
  const interval = Math.max(1, Number(rule.INTERVAL ?? 1) || 1)
  switch (rule.FREQ) {
    case 'DAILY':
      return days % interval === 0
    case 'WEEKLY': {
      const byday = rule.BYDAY ? rule.BYDAY.split(',').map((x) => x.replace(/^[+-]?\d+/, '')) : [WD[s.getUTCDay()]]
      if (!byday.includes(WD[day.getUTCDay()])) return false
      const monday = (d: Date) => d.getTime() - ((d.getUTCDay() + 6) % 7) * DAY
      return Math.round((monday(day) - monday(s)) / (7 * DAY)) % interval === 0
    }
    case 'MONTHLY': {
      if (rule.BYDAY || rule.BYSETPOS) return false
      const target = rule.BYMONTHDAY ? Number(rule.BYMONTHDAY) : start.d
      if (day.getUTCDate() !== target) return false
      const months = (day.getUTCFullYear() - s.getUTCFullYear()) * 12 + day.getUTCMonth() - s.getUTCMonth()
      return months >= 0 && months % interval === 0
    }
    default:
      return false
  }
}

function untilMs(rule: Record<string, string>, companyTz: string): number {
  if (!rule.UNTIL) return Infinity
  const m = readMoment({ name: 'UNTIL', params: {}, value: rule.UNTIL }, companyTz)
  return m ? (m.allDay ? m.ms + DAY : m.ms) : Infinity
}

// ---------- main ----------
/** The meetings that overlap one calendar day (YYYY-MM-DD, company time), earliest first. */
export function meetingsOn(ics: string, date: string, companyTz: string): Meeting[] {
  const tz = validTz(companyTz) ? companyTz : 'UTC'
  const [Y, M, D] = date.split('-').map(Number)
  const dayStart = wallToUtc(Y, M, D, 0, 0, 0, tz)
  const dayEnd = wallToUtc(Y, M, D + 1, 0, 0, 0, tz)
  const events = parseEvents(ics)

  // Occurrences that were moved or changed individually replace the repeating one.
  const overridden = new Set<string>()
  for (const e of events) {
    if (!e.recurrenceId) continue
    const m = readMoment(e.recurrenceId, tz)
    if (m) overridden.add(`${e.uid}|${m.ms}`)
  }

  const found = new Map<string, Meeting>()
  const consider = (e: Raw, startMs: number, endMs: number) => {
    if (endMs <= startMs || endMs <= dayStart || startMs >= dayEnd) return
    const s = Math.max(startMs, dayStart)
    const en = Math.min(endMs, dayEnd)
    const hm = (ms: number) => {
      const p = partsIn(ms, tz)
      return `${String(p.hour).padStart(2, '0')}:${String(p.minute).padStart(2, '0')}`
    }
    const start = hm(s)
    const end = en === dayEnd ? '23:59' : hm(en)
    if (end <= start) return
    found.set(`${e.title}|${start}|${end}`, { title: e.title, start, end })
  }

  for (const e of events) {
    if (e.cancelled || e.free) continue
    const st = readMoment(e.start, tz)
    if (!st || st.allDay) continue
    const en = e.end ? readMoment(e.end, tz) : null
    const length = en && !en.allDay ? en.ms - st.ms : e.duration ? durationMs(e.duration) : 0

    if (!e.rrule) {
      consider(e, st.ms, st.ms + length)
      continue
    }
    if (!['DAILY', 'WEEKLY', 'MONTHLY'].includes(e.rrule.FREQ)) continue
    const until = untilMs(e.rrule, tz)
    const count = e.rrule.COUNT ? Number(e.rrule.COUNT) : Infinity
    const skip = new Set<number>()
    for (const x of e.exdates) for (const v of x.value.split(',')) { const m = readMoment({ ...x, value: v }, tz); if (m) skip.add(m.ms) }

    // Look at the days around the target day, in the event's own zone.
    const around = partsIn(dayStart + 12 * 3600_000, st.tz === 'UTC' ? 'UTC' : st.tz)
    const base = Date.UTC(around.year, around.month - 1, around.day)
    for (const offset of [-1, 0, 1]) {
      const day = new Date(base + offset * DAY)
      if (!ruleHits(e.rrule, st, day)) continue
      const occ = wallToUtc(day.getUTCFullYear(), day.getUTCMonth() + 1, day.getUTCDate(), st.h, st.mi, st.s, st.tz === 'UTC' ? 'UTC' : st.tz)
      if (occ < st.ms || occ > until || skip.has(occ) || overridden.has(`${e.uid}|${occ}`)) continue
      if (count !== Infinity) {
        let n = 0
        const first = new Date(Date.UTC(st.y, st.mo - 1, st.d))
        for (let t = first.getTime(); t <= day.getTime() && n <= count; t += DAY) if (ruleHits(e.rrule, st, new Date(t))) n++
        if (n > count) continue
      }
      consider(e, occ, occ + length)
    }
  }
  return [...found.values()].sort((a, b) => a.start.localeCompare(b.start) || a.title.localeCompare(b.title))
}
