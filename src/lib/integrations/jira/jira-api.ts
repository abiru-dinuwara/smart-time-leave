// Jira Cloud REST API v3 reads and conversion into suggestion items (update 0020). Read-only: no write call exists here.
//
// Data minimisation: only the fields below are requested. Comments, descriptions, attachments, assignee e-mails and
// other people's worklogs are never stored (other people's worklogs are fetched with the issue's worklog page because
// Jira offers no per-author filter there, and are discarded in memory immediately).
//
// Two kinds of item:
//   worklog  — a worklog the connected person logged in Jira: start + duration are real, the end is start + duration.
//   activity — status changes the connected person made on an issue that day. Jira does not record how long the work
//              took, so an activity suggestion carries NO times and NO duration; the person must enter them.
import { addDays } from '@/lib/shared/dates'
import { dayWindow, zoned } from '@/lib/suggestions/time'
import { DESCRIPTION_MAX, TASK_MAX } from '@/lib/shared/validation'
import { JiraError } from './errors'
import type { Fetch } from './oauth'

const API = 'https://api.atlassian.com/ex/jira'
const SEARCH_FIELDS = ['summary', 'project']
export const MAX_ISSUES = 40            // issues read per kind per day; more than this is refused, never cut short silently
export const MAX_SEARCH_PAGES = 4
const SEARCH_PAGE = 50
export const MAX_WORKLOG_PAGES = 5
export const MAX_CHANGELOG_PAGES = 20

export interface IssueRef { id: string; key: string; summary: string; projectKey: string }

export interface RawWorklog {
  id?: string
  issueId?: string
  author?: { accountId?: string }
  started?: string
  timeSpentSeconds?: number
  updated?: string
}

export interface RawHistory {
  id?: string
  author?: { accountId?: string }
  created?: string
  items?: { field?: string; fieldId?: string; fromString?: string | null; toString?: string | null }[]
}

export interface JiraItem {
  external_id: string
  kind: 'worklog' | 'activity'
  issue_key: string
  jira_project_key: string
  title: string
  task: string
  description: string
  start_time?: string
  end_time?: string
  activity_at?: string
  source_updated?: string | null
}

export type JiraSkipReason = 'no_duration' | 'crosses_midnight' | 'not_finished' | 'invalid' | 'covered_by_worklog'
export type JiraSkipCounts = Partial<Record<JiraSkipReason, number>>
const bump = (c: JiraSkipCounts, k: JiraSkipReason) => { c[k] = (c[k] ?? 0) + 1 }

// ---------------------------------------------------------------- http

async function call<T>(path: string, token: string, f: Fetch, init?: { method?: 'POST'; body?: unknown }): Promise<T> {
  let res: Response
  try {
    res = await f(`${API}/${path}`, {
      method: init?.method ?? 'GET',
      headers: { Authorization: `Bearer ${token}`, Accept: 'application/json', ...(init?.body ? { 'Content-Type': 'application/json' } : {}) },
      body: init?.body ? JSON.stringify(init.body) : undefined,
      cache: 'no-store',
    })
  } catch {
    throw new JiraError('network', 'network')
  }
  if (res.status === 401) throw new JiraError('unauthorized', 'refused')
  if (res.status === 403) throw new JiraError('missing_permission', 'forbidden')
  if (res.status === 400) throw new JiraError('unsupported', 'bad request')
  if (res.status === 429) {
    const ra = Number(res.headers?.get?.('retry-after'))
    throw new JiraError('rate_limited', 'rate limited', Number.isFinite(ra) && ra > 0 ? ra : undefined)
  }
  if (!res.ok) throw new JiraError('api', `http ${res.status}`)
  try { return (await res.json()) as T } catch { throw new JiraError('api', 'bad response') }
}

/** Issues matching a JQL query (token pagination, bounded). Refuses (too_many) rather than returning a partial list. */
export async function searchIssues(token: string, cloudId: string, jql: string, f: Fetch = fetch): Promise<IssueRef[]> {
  const out: IssueRef[] = []
  let next: string | undefined
  for (let page = 0; page < MAX_SEARCH_PAGES; page++) {
    const j = await call<{ issues?: { id?: string; key?: string; fields?: { summary?: string; project?: { key?: string } } }[]; nextPageToken?: string; isLast?: boolean }>(
      `${encodeURIComponent(cloudId)}/rest/api/3/search/jql`, token, f,
      { method: 'POST', body: { jql, fields: SEARCH_FIELDS, maxResults: SEARCH_PAGE, ...(next ? { nextPageToken: next } : {}) } },
    )
    if (!Array.isArray(j.issues ?? [])) throw new JiraError('api', 'bad search response')
    for (const i of j.issues ?? []) {
      if (!i.id || !i.key || !/^[A-Z][A-Z0-9_]+-\d+$/.test(i.key)) continue
      out.push({ id: String(i.id), key: i.key, summary: (i.fields?.summary ?? '').toString().trim(), projectKey: (i.fields?.project?.key ?? i.key.replace(/-\d+$/, '')).toString() })
      if (out.length > MAX_ISSUES) throw new JiraError('too_many', 'too many issues')
    }
    if (j.isLast === true || !j.nextPageToken) return out
    next = j.nextPageToken
  }
  throw new JiraError('too_many', 'too many search pages')
}

export async function listIssueWorklogs(token: string, cloudId: string, issueKey: string, f: Fetch = fetch): Promise<RawWorklog[]> {
  const out: RawWorklog[] = []
  let startAt = 0
  for (let page = 0; page < MAX_WORKLOG_PAGES; page++) {
    const j = await call<{ worklogs?: RawWorklog[]; total?: number; maxResults?: number; startAt?: number }>(
      `${encodeURIComponent(cloudId)}/rest/api/3/issue/${encodeURIComponent(issueKey)}/worklog?startAt=${startAt}&maxResults=1000`, token, f)
    const list = j.worklogs ?? []
    if (!Array.isArray(list)) throw new JiraError('api', 'bad worklog response')
    out.push(...list)
    startAt += list.length
    if (!list.length || startAt >= (j.total ?? 0)) return out
  }
  throw new JiraError('too_many', 'too many worklogs')
}

export async function listIssueChangelog(token: string, cloudId: string, issueKey: string, f: Fetch = fetch): Promise<RawHistory[]> {
  const out: RawHistory[] = []
  let startAt = 0
  for (let page = 0; page < MAX_CHANGELOG_PAGES; page++) {
    const j = await call<{ values?: RawHistory[]; total?: number; isLast?: boolean }>(
      `${encodeURIComponent(cloudId)}/rest/api/3/issue/${encodeURIComponent(issueKey)}/changelog?startAt=${startAt}&maxResults=100`, token, f)
    const list = j.values ?? []
    if (!Array.isArray(list)) throw new JiraError('api', 'bad changelog response')
    out.push(...list)
    startAt += list.length
    if (!list.length || j.isLast === true || (typeof j.total === 'number' && startAt >= j.total)) return out
  }
  throw new JiraError('too_many', 'too many changes')
}

// ------------------------------------------------------------ queries

const wide = (date: string) => ({ from: addDays(date, -1), to: addDays(date, 1) })

/** Issues where the connected person logged work around this day (a day either side: Jira filters by its own time zone). */
export const worklogJql = (date: string) => {
  const w = wide(date)
  return `worklogAuthor = currentUser() AND worklogDate >= "${w.from}" AND worklogDate <= "${w.to}"`
}

/** Issues whose status the connected person changed around this day. */
export const activityJql = (date: string) => {
  const w = wide(date)
  return `status CHANGED BY currentUser() AFTER "${w.from}" BEFORE "${addDays(w.to, 1)}"`
}

// ------------------------------------------------------- conversion

/** Jira writes offsets as +0530; JavaScript wants +05:30. */
export function parseJiraTime(s: string | undefined): Date | null {
  if (!s || typeof s !== 'string') return null
  const fixed = s.replace(/([+-]\d{2})(\d{2})$/, '$1:$2')
  const d = new Date(fixed)
  return Number.isNaN(d.getTime()) ? null : d
}

const clip = (s: string, n: number) => (s.length > n ? `${s.slice(0, n - 1)}…` : s)
const titleOf = (i: IssueRef) => clip(`${i.key} - ${i.summary || '(No summary)'}`, 300)

export interface NormaliseOptions {
  /** The connected person's Atlassian account id: only their own worklogs / changes are used. */
  accountId: string
  timeZone: string
  date: string
  now: Date
}

/**
 * The person's own worklogs that START on this company-time-zone day, as items with a proposed interval
 * [start, start + time spent). Skipped (and counted): zero length, running past midnight, not finished yet, unreadable.
 * Start and end are cut down to the minute; an interval is never stretched.
 */
export function normaliseWorklogs(perIssue: { issue: IssueRef; worklogs: RawWorklog[] }[], o: NormaliseOptions): { items: JiraItem[]; skipped: JiraSkipCounts; issueKeys: Set<string> } {
  const items: JiraItem[] = []
  const skipped: JiraSkipCounts = {}
  const issueKeys = new Set<string>()
  const seen = new Set<string>()
  for (const { issue, worklogs } of perIssue) {
    for (const w of worklogs) {
      if (!w.id || w.author?.accountId !== o.accountId) continue
      const start = parseJiraTime(w.started)
      if (!start) { bump(skipped, 'invalid'); continue }
      const a = zoned(start, o.timeZone)
      if (a.date !== o.date) continue // another day
      issueKeys.add(issue.key)
      const secs = Number(w.timeSpentSeconds)
      if (!Number.isFinite(secs) || secs < 60) { bump(skipped, 'no_duration'); continue }
      const startMin = new Date(Math.floor(start.getTime() / 60000) * 60000)
      const end = new Date(startMin.getTime() + Math.floor(secs / 60) * 60000)
      const b = zoned(end, o.timeZone)
      if (b.date !== a.date) { bump(skipped, 'crosses_midnight'); continue }
      if (end.getTime() > o.now.getTime()) { bump(skipped, 'not_finished'); continue }
      const ext = `worklog:${w.id}`
      if (seen.has(ext)) continue
      seen.add(ext)
      items.push({
        external_id: ext, kind: 'worklog', issue_key: issue.key, jira_project_key: issue.projectKey,
        title: titleOf(issue), task: clip(titleOf(issue), TASK_MAX),
        description: clip(`Jira worklog on ${issue.key}: ${issue.summary || '(No summary)'}`, DESCRIPTION_MAX),
        start_time: a.time, end_time: b.time, source_updated: w.updated ? (parseJiraTime(w.updated)?.toISOString() ?? null) : null,
      })
    }
  }
  return { items: items.sort((x, y) => (x.start_time ?? '').localeCompare(y.start_time ?? '') || x.external_id.localeCompare(y.external_id)), skipped, issueKeys }
}

/**
 * One activity item per issue per day: the status changes THE CONNECTED PERSON made on this company-time-zone day.
 * No duration is ever suggested (Jira does not record how long the work took). An issue on which the person also
 * logged work that day is left out: the worklog already says how long it took.
 */
export function normaliseActivity(perIssue: { issue: IssueRef; history: RawHistory[] }[], worklogIssueKeys: Set<string>, o: NormaliseOptions): { items: JiraItem[]; skipped: JiraSkipCounts } {
  const items: JiraItem[] = []
  const skipped: JiraSkipCounts = {}
  for (const { issue, history } of perIssue) {
    const mine: { at: Date; from: string; to: string }[] = []
    for (const h of history) {
      if (h.author?.accountId !== o.accountId) continue
      const at = parseJiraTime(h.created)
      if (!at || zoned(at, o.timeZone).date !== o.date) continue
      for (const it of h.items ?? []) {
        if ((it.field ?? '').toLowerCase() !== 'status') continue
        mine.push({ at, from: (it.fromString ?? '').toString().trim(), to: (it.toString ?? '').toString().trim() })
      }
    }
    if (!mine.length) continue
    if (worklogIssueKeys.has(issue.key)) { bump(skipped, 'covered_by_worklog'); continue }
    mine.sort((a, b) => a.at.getTime() - b.at.getTime())
    const last = mine[mine.length - 1]
    const when = zoned(last.at, o.timeZone).time
    const moved = mine.length === 1 ? `moved from ${last.from || '?'} to ${last.to || '?'}` : `${mine.length} status changes, last: ${last.from || '?'} to ${last.to || '?'}`
    items.push({
      external_id: `activity:${issue.id}:${o.date}`, kind: 'activity', issue_key: issue.key, jira_project_key: issue.projectKey,
      title: clip(`${titleOf(issue)} (${moved})`, 400), task: clip(titleOf(issue), TASK_MAX),
      description: clip(`Jira activity on ${issue.key} (${issue.summary || '(No summary)'}): ${moved} at ${when}. The time spent was not recorded in Jira; confirm the hours yourself.`, DESCRIPTION_MAX),
      activity_at: last.at.toISOString(),
    })
  }
  return { items: items.sort((x, y) => x.issue_key.localeCompare(y.issue_key)), skipped }
}

export { dayWindow }
