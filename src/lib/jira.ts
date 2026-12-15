// Optional Jira task picker (read-only). One company-wide connection set in the server's
// environment by the administrator: nothing is stored in the database, nothing is sent to Jira
// except a search text, and nobody enters a Jira password or token in the app.
//
//   JIRA_SITE_URL   https://yourcompany.atlassian.net
//   JIRA_EMAIL      the Jira account the app searches as (a read-only service account is best)
//   JIRA_API_TOKEN  that account's API token (https://id.atlassian.com/manage-profile/security/api-tokens)

export interface JiraIssue { key: string; summary: string }

export interface JiraConfig { site: string; email: string; token: string }

/** The connection, or null when Jira is not set up (the picker then stays hidden). */
export function jiraConfig(env: Record<string, string | undefined> = process.env): JiraConfig | null {
  const site = env.JIRA_SITE_URL?.trim().replace(/\/+$/, '')
  const email = env.JIRA_EMAIL?.trim()
  const token = env.JIRA_API_TOKEN?.trim()
  if (!site || !email || !token) return null
  try {
    const u = new URL(site)
    if (u.protocol !== 'https:' || u.username || u.password || u.search || u.hash || u.pathname !== '/') return null
  } catch {
    return null
  }
  return { site, email, token }
}

const KEY_RE = /^[A-Za-z][A-Za-z0-9_]+-\d+$/

/** The text a person typed, made safe to put inside a JQL string. */
const jqlText = (q: string) => q.replace(/[^\p{L}\p{N} _.-]/gu, ' ').replace(/\s+/g, ' ').trim().slice(0, 80)

/** JQL for the search box: an exact issue key, or words from the title; open issues first. */
export function buildJql(query: string): string | null {
  const q = jqlText(query)
  if (q.length < 2) return null
  if (KEY_RE.test(q)) return `key = "${q.toUpperCase()}" OR (text ~ "${q}*" AND statusCategory != Done) ORDER BY updated DESC`
  return `text ~ "${q.split(' ').join('* ')}*" AND statusCategory != Done ORDER BY updated DESC`
}

export function mapIssues(json: unknown): JiraIssue[] {
  const issues = (json as { issues?: unknown })?.issues
  if (!Array.isArray(issues)) return []
  const out: JiraIssue[] = []
  for (const i of issues.slice(0, 10)) {
    const key = (i as { key?: unknown })?.key
    const summary = (i as { fields?: { summary?: unknown } })?.fields?.summary
    if (typeof key === 'string' && KEY_RE.test(key) && typeof summary === 'string') out.push({ key, summary: summary.replace(/\s+/g, ' ').trim().slice(0, 150) })
  }
  return out
}

/** The text put in the entry's Task field when an issue is picked. */
export const issueTaskText = (i: JiraIssue) => `${i.key} ${i.summary}`.slice(0, 200)

export async function searchJira(cfg: JiraConfig, query: string): Promise<{ ok: true; issues: JiraIssue[] } | { ok: false; error: string }> {
  const jql = buildJql(query)
  if (!jql) return { ok: true, issues: [] }
  try {
    const url = `${cfg.site}/rest/api/3/search/jql?${new URLSearchParams({ jql, fields: 'summary', maxResults: '10' }).toString()}`
    const res = await fetch(url, {
      headers: { Accept: 'application/json', Authorization: `Basic ${Buffer.from(`${cfg.email}:${cfg.token}`).toString('base64')}` },
      signal: AbortSignal.timeout(6000),
      cache: 'no-store',
    })
    if (res.status === 401 || res.status === 403) return { ok: false, error: 'Jira did not accept the connection. Ask your administrator to check it.' }
    if (!res.ok) return { ok: false, error: 'Jira could not search right now.' }
    return { ok: true, issues: mapIssues(await res.json()) }
  } catch {
    return { ok: false, error: 'Could not reach Jira.' }
  }
}
