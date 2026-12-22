// Atlassian OAuth 2.0 (3LO) authorization-code flow (update 0020). Pure functions over an injectable fetch,
// so every step is tested with mocked Atlassian responses (a mocked test does NOT prove real OAuth works).
//
// Facts used here come from developer.atlassian.com ("OAuth 2.0 (3LO) apps"):
//   - authorize: https://auth.atlassian.com/authorize with audience=api.atlassian.com, prompt=consent
//   - token:     POST https://auth.atlassian.com/oauth/token, JSON body
//   - refresh tokens ROTATE: every refresh returns a new refresh token and the old one stops working
//   - PKCE is not documented for 3LO, so it is not used; the one-use, person-bound, expiring state does the job
//   - no token-revocation endpoint is documented: disconnecting deletes the stored credentials
import { JIRA_SCOPES, JIRA_WORK_SCOPE, type JiraConfig } from './config'
import { JiraError } from './errors'

export type Fetch = typeof fetch

const AUTH_URL = 'https://auth.atlassian.com/authorize'
const TOKEN_URL = 'https://auth.atlassian.com/oauth/token'
const ME_URL = 'https://api.atlassian.com/me'
const RESOURCES_URL = 'https://api.atlassian.com/oauth/token/accessible-resources'

export { newState } from '../google/oauth'

export function buildAuthUrl(cfg: JiraConfig, state: string): string {
  const q = new URLSearchParams({
    audience: 'api.atlassian.com',
    client_id: cfg.clientId,
    scope: JIRA_SCOPES.join(' '),
    redirect_uri: cfg.redirectUri,
    state,
    response_type: 'code',
    prompt: 'consent',
  })
  return `${AUTH_URL}?${q.toString()}`
}

export interface TokenSet {
  accessToken: string
  refreshToken: string | null
  expiresAt: Date
  scopes: string[]
}

async function postJson(url: string, body: Record<string, string>, f: Fetch): Promise<{ status: number; json: Record<string, unknown>; retryAfter?: number }> {
  let res: Response
  try {
    res = await f(url, { method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json' }, body: JSON.stringify(body), cache: 'no-store' })
  } catch {
    throw new JiraError('network', 'network')
  }
  let json: Record<string, unknown> = {}
  try { json = (await res.json()) as Record<string, unknown> } catch { /* empty body */ }
  const ra = Number(res.headers?.get?.('retry-after'))
  return { status: res.status, json, retryAfter: Number.isFinite(ra) && ra > 0 ? ra : undefined }
}

function toTokenSet(json: Record<string, unknown>, now: Date): TokenSet {
  const access = typeof json.access_token === 'string' ? json.access_token : ''
  const expires = Number(json.expires_in)
  if (!access || !Number.isFinite(expires) || expires <= 0) throw new JiraError('api', 'bad token response')
  return {
    accessToken: access,
    refreshToken: typeof json.refresh_token === 'string' && json.refresh_token ? json.refresh_token : null,
    expiresAt: new Date(now.getTime() + expires * 1000),
    scopes: typeof json.scope === 'string' ? json.scope.split(/\s+/).filter(Boolean) : [],
  }
}

export async function exchangeCode(cfg: JiraConfig, code: string, f: Fetch = fetch, now = new Date()): Promise<TokenSet> {
  const { status, json, retryAfter } = await postJson(TOKEN_URL, {
    grant_type: 'authorization_code', client_id: cfg.clientId, client_secret: cfg.clientSecret, code, redirect_uri: cfg.redirectUri,
  }, f)
  if (status === 429) throw new JiraError('rate_limited', 'rate limited', retryAfter)
  if (status >= 500) throw new JiraError('api', 'atlassian unavailable')
  if (status !== 200) throw new JiraError(json.error === 'invalid_grant' ? 'revoked' : 'api', String(json.error ?? 'token exchange failed').slice(0, 60))
  return toTokenSet(json, now)
}

/**
 * A refresh that Atlassian refuses with invalid_grant (HTTP 403) means the person removed access, the refresh token
 * expired (90 days unused) or it was already replaced by a newer one: reconnect. The response carries a NEW refresh
 * token that the caller MUST store; the old one is no longer valid.
 */
export async function refreshAccessToken(cfg: JiraConfig, refreshToken: string, f: Fetch = fetch, now = new Date()): Promise<TokenSet> {
  const { status, json, retryAfter } = await postJson(TOKEN_URL, {
    grant_type: 'refresh_token', client_id: cfg.clientId, client_secret: cfg.clientSecret, refresh_token: refreshToken,
  }, f)
  if (status === 429) throw new JiraError('rate_limited', 'rate limited', retryAfter)
  if (status >= 500) throw new JiraError('api', 'atlassian unavailable')
  if (status !== 200) {
    const err = String(json.error ?? '')
    const revoked = err === 'invalid_grant' || err === 'invalid_token' || status === 403 || status === 401
    throw new JiraError(revoked ? 'revoked' : 'api', err.slice(0, 60) || 'refresh failed')
  }
  return toTokenSet(json, now)
}

async function getJson<T>(url: string, token: string, f: Fetch): Promise<T> {
  let res: Response
  try {
    res = await f(url, { headers: { Authorization: `Bearer ${token}`, Accept: 'application/json' }, cache: 'no-store' })
  } catch {
    throw new JiraError('network', 'network')
  }
  if (res.status === 401) throw new JiraError('unauthorized', 'refused')
  if (res.status === 403) throw new JiraError('missing_permission', 'forbidden')
  if (res.status === 429) throw new JiraError('rate_limited', 'rate limited', Number(res.headers?.get?.('retry-after')) || undefined)
  if (!res.ok) throw new JiraError('api', `http ${res.status}`)
  try { return (await res.json()) as T } catch { throw new JiraError('api', 'bad response') }
}

export interface JiraAccount { accountId: string; email: string; name: string }

/** Who is connected. The e-mail can be hidden by the person's Atlassian privacy settings; the account id is always present. */
export async function fetchAccount(accessToken: string, f: Fetch = fetch): Promise<JiraAccount> {
  const j = await getJson<{ account_id?: string; email?: string; name?: string; nickname?: string }>(ME_URL, accessToken, f)
  if (!j.account_id) throw new JiraError('api', 'no account')
  const accountId = String(j.account_id).slice(0, 128)
  const email = typeof j.email === 'string' && j.email.includes('@') ? j.email.trim().toLowerCase() : ''
  const name = (j.name ?? j.nickname ?? '').toString().trim().slice(0, 120)
  return { accountId, email: email || `${accountId}`.toLowerCase().slice(0, 300), name }
}

export interface JiraSite { id: string; name: string; url: string }

/** Jira sites the person can reach with this grant. Other Atlassian products (Confluence, ...) are left out. */
export async function fetchSites(accessToken: string, f: Fetch = fetch): Promise<JiraSite[]> {
  const j = await getJson<unknown>(RESOURCES_URL, accessToken, f)
  if (!Array.isArray(j)) throw new JiraError('api', 'bad sites response')
  const out: JiraSite[] = []
  const seen = new Set<string>()
  for (const r of j as { id?: unknown; name?: unknown; url?: unknown; scopes?: unknown }[]) {
    const id = typeof r.id === 'string' ? r.id : ''
    const url = typeof r.url === 'string' ? r.url : ''
    const scopes = Array.isArray(r.scopes) ? (r.scopes as unknown[]).filter((s): s is string => typeof s === 'string') : []
    if (!/^[0-9a-f-]{36}$/i.test(id) || seen.has(id)) continue
    if (!scopes.includes(JIRA_WORK_SCOPE)) continue
    seen.add(id)
    out.push({ id, name: (typeof r.name === 'string' && r.name.trim() ? r.name.trim() : url).slice(0, 200), url: url.slice(0, 300) })
  }
  return out.slice(0, 50)
}

export const hasWorkScope = (scopes: string[]) => scopes.includes(JIRA_WORK_SCOPE)
