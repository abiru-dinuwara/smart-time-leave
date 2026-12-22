// Atlassian Personal Data Reporting (update 0021). The app stores the Atlassian account id and e-mail of people who
// connected Jira. Atlassian requires such apps to report those accounts and to ERASE or REFRESH the data of accounts it
// answers with "closed" or "updated". Written against small interfaces and an injectable fetch so it is tested without
// Atlassian or a database. Never logs account ids, e-mails or tokens.
import { getAccessToken, type Deps } from './service'
import { fetchAccount, type Fetch } from './oauth'
import { JiraError } from './errors'

export const REPORT_URL = 'https://api.atlassian.com/app/report-accounts/'
export const REPORT_BATCH = 90 // Atlassian accepts at most 90 accounts per request

export interface PrivacyAccount { userId: string; accountId: string; refreshedAt: Date }

export interface PrivacyStore {
  listAccounts(): Promise<PrivacyAccount[]>
  /** Erase the person's Jira connection, stored credentials and unaccepted Jira suggestions. */
  erase(userId: string): Promise<boolean>
  /** Record a refreshed e-mail and the new retrieval time. */
  refreshed(userId: string, email: string): Promise<boolean>
  audit(action: 'Jira personal data erased' | 'Jira personal data refreshed' | 'Jira personal data report', detail: string): Promise<void>
}

export type ReportAction = { accountId: string; status: 'closed' | 'updated' }
export type ReportResult =
  | { kind: 'none' }
  | { kind: 'actions'; actions: ReportAction[] }
  | { kind: 'rate_limited'; retryAfterSeconds: number | null }
  | { kind: 'error'; status: number }

/** One call to the reporting resource for up to 90 accounts. */
export async function reportAccounts(token: string, accounts: { accountId: string; updatedAt: Date }[], f: Fetch = fetch): Promise<ReportResult> {
  if (accounts.length === 0) return { kind: 'none' }
  if (accounts.length > REPORT_BATCH) throw new Error('too many accounts for one report')
  let res: Response
  try {
    res = await f(REPORT_URL, {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify({ accounts: accounts.map((a) => ({ accountId: a.accountId, updatedAt: a.updatedAt.toISOString() })) }),
      cache: 'no-store',
    })
  } catch {
    return { kind: 'error', status: 0 }
  }
  if (res.status === 204) return { kind: 'none' }
  if (res.status === 429) { const n = Number(res.headers?.get?.('retry-after')); return { kind: 'rate_limited', retryAfterSeconds: Number.isFinite(n) && n > 0 ? n : null } }
  if (res.status !== 200) return { kind: 'error', status: res.status }
  let json: unknown
  try { json = await res.json() } catch { return { kind: 'error', status: 200 } }
  const list = (json as { accounts?: unknown })?.accounts
  if (!Array.isArray(list)) return { kind: 'error', status: 200 }
  const actions: ReportAction[] = []
  for (const x of list as { accountId?: unknown; status?: unknown }[]) {
    if (typeof x?.accountId === 'string' && (x.status === 'closed' || x.status === 'updated')) actions.push({ accountId: x.accountId, status: x.status })
  }
  return actions.length ? { kind: 'actions', actions } : { kind: 'none' }
}

export interface PrivacyRunSummary {
  accounts: number; reported: number; closedErased: number; updatedRefreshed: number; updatedErased: number
  stopped: 'rate_limited' | 'error' | 'no_token' | null
}

/**
 * One weekly run. A person whose account is "closed" has the connection and credentials erased. For "updated" the
 * e-mail is fetched again with the person's own token; if that is impossible (access removed) the data is erased,
 * because Atlassian requires "erase or refresh". Accounts are reported in batches of 90.
 */
export async function runPrivacyCycle(d: Deps, ps: PrivacyStore): Promise<PrivacyRunSummary> {
  const all = await ps.listAccounts()
  const out: PrivacyRunSummary = { accounts: all.length, reported: 0, closedErased: 0, updatedRefreshed: 0, updatedErased: 0, stopped: null }
  if (all.length === 0) return out

  // Atlassian asks for the token of an authorised account; any connected person's valid token is used.
  let reporterToken: string | null = null
  for (const a of all) {
    try { reporterToken = (await getAccessToken(d, a.userId)).token; break } catch { /* try the next connection */ }
  }
  if (!reporterToken) { out.stopped = 'no_token'; return out }

  const byAccount = new Map<string, PrivacyAccount[]>()
  for (const a of all) byAccount.set(a.accountId, [...(byAccount.get(a.accountId) ?? []), a])
  // one entry per Atlassian account; the OLDEST retrieval time of that account (Atlassian's rule)
  const unique = [...byAccount.entries()].map(([accountId, rows]) => ({ accountId, updatedAt: new Date(Math.min(...rows.map((r) => r.refreshedAt.getTime()))) }))

  for (let i = 0; i < unique.length; i += REPORT_BATCH) {
    const batch = unique.slice(i, i + REPORT_BATCH)
    const r = await reportAccounts(reporterToken, batch, d.fetch)
    if (r.kind === 'rate_limited') { out.stopped = 'rate_limited'; break } // the rest is reported in the next run
    if (r.kind === 'error') { out.stopped = 'error'; break }
    out.reported += batch.length
    if (r.kind !== 'actions') continue
    for (const act of r.actions) {
      for (const row of byAccount.get(act.accountId) ?? []) {
        if (act.status === 'closed') {
          if (await ps.erase(row.userId)) { out.closedErased++; await ps.audit('Jira personal data erased', 'Atlassian reported an account as closed; its stored Jira connection and credentials were erased.') }
          continue
        }
        // "updated": refresh with the person's own token, otherwise erase
        try {
          const t = await getAccessToken(d, row.userId)
          const acct = await fetchAccount(t.token, d.fetch)
          if (acct.accountId !== row.accountId) throw new JiraError('api', 'account mismatch')
          await ps.refreshed(row.userId, acct.email)
          out.updatedRefreshed++
          await ps.audit('Jira personal data refreshed', 'Atlassian reported updated account data; the stored e-mail was fetched again.')
        } catch {
          if (await ps.erase(row.userId)) { out.updatedErased++; await ps.audit('Jira personal data erased', 'Atlassian reported updated account data that could not be refreshed; the stored Jira connection and credentials were erased.') }
        }
      }
    }
  }
  if (out.stopped === null) await ps.audit('Jira personal data report', `Reported ${out.reported} Jira account(s) to Atlassian: ${out.closedErased} erased (closed), ${out.updatedRefreshed} refreshed, ${out.updatedErased} erased (not refreshable).`)
  return out
}
