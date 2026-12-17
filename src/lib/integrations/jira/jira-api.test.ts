import test from 'node:test'
import assert from 'node:assert/strict'
import { JiraError } from './errors'
import {
  activityJql, listIssueChangelog, listIssueWorklogs, MAX_ISSUES, normaliseActivity, normaliseWorklogs, parseJiraTime, searchIssues, worklogJql,
  type IssueRef, type RawHistory, type RawWorklog,
} from './jira-api'

// MOCKED Jira: fixtures only. They follow the documented v3 response shapes but do NOT prove behaviour of a real Jira site.
const TZ = 'Asia/Colombo' // UTC+05:30, no DST
const DATE = '2026-12-17'
const NOW = new Date('2026-12-17T12:30:00Z') // 18:00 in Colombo
const ME = 'acc-me'
const ISSUE: IssueRef = { id: '10001', key: 'PAY-102', summary: 'Implement payroll API', projectKey: 'PAY' }
const o = { accountId: ME, timeZone: TZ, date: DATE, now: NOW }
const wl = (id: string, started: string, secs: number, author = ME): RawWorklog => ({ id, author: { accountId: author }, started, timeSpentSeconds: secs, updated: '2026-12-17T10:00:00.000+0530' })

test('Jira times with +0530 style offsets are read correctly', () => {
  assert.equal(parseJiraTime('2026-12-17T09:00:00.000+0530')?.toISOString(), '2026-12-17T03:30:00.000Z')
  assert.equal(parseJiraTime('2026-12-17T09:00:00.000-0800')?.toISOString(), '2026-12-17T17:00:00.000Z')
  assert.equal(parseJiraTime('2026-12-17T09:00:00.000+0000')?.toISOString(), '2026-12-17T09:00:00.000Z')
  assert.equal(parseJiraTime('garbage'), null)
  assert.equal(parseJiraTime(undefined), null)
})

test('JQL covers a day either side (Jira filters by its own time zone) and only the connected person', () => {
  assert.equal(worklogJql(DATE), 'worklogAuthor = currentUser() AND worklogDate >= "2026-12-16" AND worklogDate <= "2026-12-18"')
  assert.equal(activityJql(DATE), 'status CHANGED BY currentUser() AFTER "2026-12-16" BEFORE "2026-12-19"')
})

test('a worklog becomes a proposed interval [start, start + time spent) in the company time zone', () => {
  const r = normaliseWorklogs([{ issue: ISSUE, worklogs: [wl('9001', '2026-12-17T09:00:00.000+0530', 7200)] }], o)
  assert.equal(r.items.length, 1)
  const i = r.items[0]
  assert.equal(i.external_id, 'worklog:9001'); assert.equal(i.kind, 'worklog')
  assert.equal(i.start_time, '09:00'); assert.equal(i.end_time, '11:00')
  assert.equal(i.issue_key, 'PAY-102'); assert.equal(i.jira_project_key, 'PAY')
  assert.equal(i.title, 'PAY-102 - Implement payroll API')
  assert.ok(i.description.startsWith('Jira worklog on PAY-102'))
  assert.ok(r.issueKeys.has('PAY-102'))
})

test('time zone conversion: a worklog stored in UTC or another zone lands on the right company time', () => {
  const utc = normaliseWorklogs([{ issue: ISSUE, worklogs: [wl('1', '2026-12-17T03:30:00.000+0000', 3600)] }], o).items[0]
  assert.equal(utc.start_time, '09:00')
  const la = normaliseWorklogs([{ issue: ISSUE, worklogs: [wl('2', '2026-12-16T20:00:00.000-0800', 1800)] }], o).items[0] // 04:00Z = 09:30 Colombo
  assert.equal(la.start_time, '09:30'); assert.equal(la.end_time, '10:00')
})

test('a worklog that starts on another company day is not imported for this day', () => {
  const late = wl('1', '2026-12-16T23:30:00.000+0530', 3600) // previous day in Colombo
  const next = wl('2', '2026-12-18T00:30:00.000+0530', 3600)
  assert.equal(normaliseWorklogs([{ issue: ISSUE, worklogs: [late, next] }], o).items.length, 0)
})

test('only the connected person\'s own worklogs are used (activity ownership)', () => {
  const r = normaliseWorklogs([{ issue: ISSUE, worklogs: [wl('1', '2026-12-17T09:00:00.000+0530', 3600, 'someone-else'), wl('2', '2026-12-17T10:00:00.000+0530', 3600)] }], o)
  assert.deepEqual(r.items.map((i) => i.external_id), ['worklog:2'])
})

test('invalid worklogs are skipped and counted: zero length, past midnight, not finished, unreadable', () => {
  const r = normaliseWorklogs([{ issue: ISSUE, worklogs: [
    wl('a', '2026-12-17T09:00:00.000+0530', 30),            // under a minute
    wl('b', '2026-12-17T23:00:00.000+0530', 7200),          // ends 01:00 next day
    wl('c', '2026-12-17T17:00:00.000+0530', 7200),          // ends 19:00, now is 18:00
    wl('d', 'not a time', 3600),
    { id: 'e', author: { accountId: ME }, started: '2026-12-17T09:00:00.000+0530' }, // no timeSpentSeconds
    wl('ok', '2026-12-17T09:00:00.000+0530', 3600),
  ] }], o)
  assert.deepEqual(r.items.map((i) => i.external_id), ['worklog:ok'])
  assert.deepEqual(r.skipped, { no_duration: 2, crosses_midnight: 1, not_finished: 1, invalid: 1 })
})

test('minutes are cut down, never rounded up (no invented time) and the same worklog id is imported once', () => {
  const r = normaliseWorklogs([{ issue: ISSUE, worklogs: [wl('1', '2026-12-17T09:00:40.000+0530', 3599), wl('1', '2026-12-17T09:00:40.000+0530', 3599)] }], o)
  assert.equal(r.items.length, 1)
  assert.equal(r.items[0].start_time, '09:00'); assert.equal(r.items[0].end_time, '09:59')
})

const h = (id: string, at: string, author: string, items: RawHistory['items']): RawHistory => ({ id, author: { accountId: author }, created: at, items })
const st = (from: string, to: string) => ({ field: 'status', fromString: from, toString: to })

test('task activity: the connected person\'s own status changes, no times and no duration', () => {
  const r = normaliseActivity([{ issue: ISSUE, history: [
    h('1', '2026-12-17T14:05:00.000+0530', ME, [st('In Progress', 'Done')]),
    h('2', '2026-12-17T15:00:00.000+0530', 'someone-else', [st('Done', 'Reopened')]),   // someone else's change
    h('3', '2026-12-17T11:00:00.000+0530', ME, [{ field: 'assignee', fromString: 'A', toString: 'B' }]), // not a status change
    h('4', '2026-12-16T11:00:00.000+0530', ME, [st('To Do', 'In Progress')]),           // another day
  ] }], new Set(), o)
  assert.equal(r.items.length, 1)
  const i = r.items[0]
  assert.equal(i.kind, 'activity'); assert.equal(i.external_id, 'activity:10001:2026-12-17')
  assert.equal(i.start_time, undefined); assert.equal(i.end_time, undefined)
  assert.ok(i.activity_at?.startsWith('2026-12-17T08:35:00'))
  assert.ok(i.title.includes('moved from In Progress to Done'))
  assert.ok(i.description.includes('time spent was not recorded in Jira'))
})

test('several status changes on one issue become ONE activity item for the day', () => {
  const r = normaliseActivity([{ issue: ISSUE, history: [
    h('1', '2026-12-17T09:00:00.000+0530', ME, [st('To Do', 'In Progress')]),
    h('2', '2026-12-17T16:00:00.000+0530', ME, [st('In Progress', 'In Review')]),
  ] }], new Set(), o)
  assert.equal(r.items.length, 1)
  assert.ok(r.items[0].title.includes('2 status changes, last: In Progress to In Review'))
})

test('an issue where the person also logged work is not repeated as activity (no duplicate, the worklog has the hours)', () => {
  const r = normaliseActivity([{ issue: ISSUE, history: [h('1', '2026-12-17T14:05:00.000+0530', ME, [st('In Progress', 'Done')])] }], new Set(['PAY-102']), o)
  assert.equal(r.items.length, 0)
  assert.deepEqual(r.skipped, { covered_by_worklog: 1 })
})

// --------------------------------------------------------------- http
type Reply = { status: number; json?: unknown; headers?: Record<string, string> }
function mock(replies: Reply[]) {
  const calls: { url: string; method: string; body: unknown; auth: string | null }[] = []
  const f = (async (url: string, init?: RequestInit) => {
    const hd = (init?.headers ?? {}) as Record<string, string>
    calls.push({ url, method: init?.method ?? 'GET', body: typeof init?.body === 'string' ? JSON.parse(init.body) : null, auth: hd.Authorization ?? null })
    const r = replies.shift() ?? { status: 500 }
    return new Response(JSON.stringify(r.json ?? {}), { status: r.status, headers: r.headers })
  }) as unknown as typeof fetch
  return { f, calls }
}
const CLOUD = '1324a887-45db-1bf4-1e99-ef0ff456d421'
const issue = (n: number) => ({ id: String(1000 + n), key: `PAY-${n}`, fields: { summary: `Issue ${n}`, project: { key: 'PAY' } } })

test('issue search uses the cloud-id API address, the new search/jql endpoint and a Bearer token', async () => {
  const m = mock([{ status: 200, json: { issues: [issue(1)], isLast: true } }])
  const r = await searchIssues('AT', CLOUD, 'x = 1', m.f)
  assert.deepEqual(r, [{ id: '1001', key: 'PAY-1', summary: 'Issue 1', projectKey: 'PAY' }])
  assert.equal(m.calls[0].url, `https://api.atlassian.com/ex/jira/${CLOUD}/rest/api/3/search/jql`)
  assert.equal(m.calls[0].method, 'POST'); assert.equal(m.calls[0].auth, 'Bearer AT')
  assert.deepEqual((m.calls[0].body as { fields: string[] }).fields, ['summary', 'project'])
})

test('issue search follows nextPageToken', async () => {
  const m = mock([{ status: 200, json: { issues: [issue(1)], nextPageToken: 'T2', isLast: false } }, { status: 200, json: { issues: [issue(2)], isLast: true } }])
  const r = await searchIssues('AT', CLOUD, 'x', m.f)
  assert.deepEqual(r.map((i) => i.key), ['PAY-1', 'PAY-2'])
  assert.equal((m.calls[1].body as { nextPageToken?: string }).nextPageToken, 'T2')
})

test('more issues than the safe limit are refused, never cut short', async () => {
  const many = Array.from({ length: MAX_ISSUES + 1 }, (_, i) => issue(i + 1))
  await assert.rejects(searchIssues('AT', CLOUD, 'x', mock([{ status: 200, json: { issues: many, isLast: true } }]).f), (e: unknown) => e instanceof JiraError && e.code === 'too_many')
})

test('Jira answers are mapped to safe error codes', async () => {
  const code = async (status: number, headers?: Record<string, string>) => {
    try { await searchIssues('AT', CLOUD, 'x', mock([{ status, headers }]).f) } catch (e) { return e as JiraError }
    throw new Error('did not throw')
  }
  assert.equal((await code(401)).code, 'unauthorized')
  assert.equal((await code(403)).code, 'missing_permission')
  assert.equal((await code(400)).code, 'unsupported')
  assert.equal((await code(500)).code, 'api')
  const rl = await code(429, { 'retry-after': '30' })
  assert.equal(rl.code, 'rate_limited'); assert.equal(rl.retryAfterSeconds, 30)
})

test('worklogs of an issue are read page by page (startAt) and the author filter is applied by the caller', async () => {
  const m = mock([
    { status: 200, json: { worklogs: [wl('1', '2026-12-17T09:00:00.000+0530', 60), wl('2', '2026-12-17T09:00:00.000+0530', 60)], total: 3 } },
    { status: 200, json: { worklogs: [wl('3', '2026-12-17T09:00:00.000+0530', 60)], total: 3 } },
  ])
  const r = await listIssueWorklogs('AT', CLOUD, 'PAY-102', m.f)
  assert.equal(r.length, 3)
  assert.ok(m.calls[0].url.includes('/issue/PAY-102/worklog?startAt=0&maxResults=1000'))
  assert.ok(m.calls[1].url.includes('startAt=2'))
})

test('the changelog is read page by page and an unreadable one is an error (never guessed)', async () => {
  const m = mock([{ status: 200, json: { values: [h('1', '2026-12-17T09:00:00.000+0530', ME, [st('a', 'b')])], isLast: true } }])
  assert.equal((await listIssueChangelog('AT', CLOUD, 'PAY-102', m.f)).length, 1)
  assert.ok(m.calls[0].url.includes('/issue/PAY-102/changelog?startAt=0&maxResults=100'))
  await assert.rejects(listIssueChangelog('AT', CLOUD, 'PAY-102', mock([{ status: 404 }]).f), (e: unknown) => e instanceof JiraError && e.code === 'api')
})
