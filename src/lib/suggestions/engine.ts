// The deterministic, rule-based suggestion engine (update 0019). No AI service, no randomness:
// the same calendar and the same projects always give the same suggestions.
//
//   PAY - Project Planning Meeting, 09:00-10:30  ->  project PAY, task "Project Planning Meeting",
//   09:00-10:30, 1h 30min suggested.
//
// Only projects the person may log time on are ever offered (the caller passes exactly those).
// A project is never invented: no match -> the person chooses; several matches -> the person chooses.
import type { ActivityCandidate } from '@/lib/integrations/types'
import { CALENDAR_ATTENDANCE_REVIEW } from '@/lib/integrations/types'
import { DESCRIPTION_MAX, TASK_MAX } from '@/lib/validation'
import { minutesBetween, zoned } from './time'

export interface ProjectRef { id: string; code: string; name: string }

export interface SuggestionDraft {
  externalId: string
  sourceId: string
  title: string
  workDate: string
  startTime: string
  endTime: string
  durationMin: number
  projectId: string | null
  candidateProjectIds: string[]
  task: string
  description: string
  response: ActivityCandidate['selfResponse']
  sourceUpdated: Date | null
}

const esc = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
const norm = (s: string) => s.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim()

interface Span { index: number; length: number }

/**
 * Project codes are upper-case (A-Z, 0-9, _ and -). "PAY", "PAY-123" (a ticket key) and "[pay]" name the
 * project; "pay" or "Pay" inside a sentence does not. Any case counts only where it clearly names a project:
 * the first word of the title when a separator follows it ("pay - standup"), or inside brackets.
 */
function codeMatch(title: string, code: string): Span | null {
  const tail = `(?:-\\d+)?(?=$|[^A-Za-z0-9_-])`
  const strict = new RegExp(`(?<![A-Za-z0-9_-])${esc(code)}${tail}`).exec(title)
  if (strict) return { index: strict.index, length: strict[0].length }
  const lead = new RegExp(`^\\s*[\\[(]?(${esc(code)}(?:-\\d+)?)(?=\\s*[-–—:|/\\])])`, 'i').exec(title)
  if (lead) return { index: title.indexOf(lead[1], lead.index), length: lead[1].length }
  const bracket = new RegExp(`[\\[(]\\s*(${esc(code)})\\s*[\\])]`, 'i').exec(title)
  if (bracket) return { index: title.indexOf(bracket[1], bracket.index), length: bracket[1].length }
  return null
}

function nameSpan(title: string, name: string): Span | null {
  const words = name.trim().split(/[^\p{L}\p{N}]+/u).filter(Boolean)
  if (norm(name).length < 4 || !words.length) return null // too short to be a reliable phrase
  const re = new RegExp(`(?<![\\p{L}\\p{N}])${words.map(esc).join('[^\\p{L}\\p{N}]+')}(?![\\p{L}\\p{N}])`, 'iu')
  const m = re.exec(title)
  return m ? { index: m.index, length: m[0].length } : null
}

/** Projects whose code or name appears in the title, in order of appearance. */
export function matchProjects(title: string, projects: ProjectRef[]): ProjectRef[] {
  const hits: { p: ProjectRef; at: number }[] = []
  for (const p of projects) {
    const c = codeMatch(title, p.code)
    const n = c ? null : nameSpan(title, p.name)
    if (c) hits.push({ p, at: c.index })
    else if (n) hits.push({ p, at: n.index })
  }
  return hits.sort((x, y) => x.at - y.at || x.p.code.localeCompare(y.p.code)).map((h) => h.p)
}

/** The title without the project code/name and the separators around it: "PAY - Project Planning Meeting" -> "Project Planning Meeting". */
export function extractTask(title: string, matched: ProjectRef[]): string {
  let t = title
  for (const p of matched) {
    const span = codeMatch(t, p.code) ?? nameSpan(t, p.name)
    if (span) t = `${t.slice(0, span.index)} ${t.slice(span.index + span.length)}`
  }
  t = t.replace(/\(\s*\)|\[\s*\]/g, ' ').replace(/\s+/g, ' ')
  t = t.replace(/^[\s\-–—:|•·/,;.]+|[\s\-–—:|•·/,;.]+$/g, '').trim()
  if (!t) t = title.trim()
  return t.slice(0, TASK_MAX)
}

export function buildSuggestions(candidates: ActivityCandidate[], projects: ProjectRef[], timeZone: string, sourceLabel = 'Google Calendar'): SuggestionDraft[] {
  const out: SuggestionDraft[] = []
  for (const c of candidates) {
    const a = zoned(c.start, timeZone)
    const b = zoned(c.end, timeZone)
    const duration = minutesBetween(a.time, b.time)
    if (a.date !== b.date || duration <= 0) continue // never invent working hours
    // Assign a project automatically only for a unique match; ambiguous candidates stay available for review.
    const matched = matchProjects(c.title, projects)
    out.push({
      externalId: c.externalId,
      sourceId: c.sourceId,
      title: c.title,
      workDate: a.date,
      startTime: a.time,
      endTime: b.time,
      durationMin: duration,
      projectId: matched.length === 1 ? matched[0].id : null,
      candidateProjectIds: matched.length > 1 ? matched.map((m) => m.id) : [],
      task: extractTask(c.title, matched),
      description: `${c.attendanceUnverified ? `${CALENDAR_ATTENDANCE_REVIEW} ` : ''}Meeting from ${sourceLabel}: ${c.title}`.slice(0, DESCRIPTION_MAX),
      response: c.selfResponse,
      sourceUpdated: c.updated,
    })
  }
  // Sort by start time and then source id so equivalent imports display in a stable order.
  return out.sort((x, y) => x.startTime.localeCompare(y.startTime) || x.externalId.localeCompare(y.externalId))
}
