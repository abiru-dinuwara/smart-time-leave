// Google OAuth 2.0 authorization-code flow with PKCE (update 0019). Pure functions over an
// injectable fetch, so every step is tested with mocked Google responses.
import { createHash, randomBytes } from 'node:crypto'
import { CALENDAR_SCOPE, CALENDAR_WRITE_SCOPE, GOOGLE_SCOPES, GOOGLE_SCOPES_WITH_WRITE, type GoogleConfig } from './config'
import { GoogleError } from './errors'

export type Fetch = typeof fetch

const AUTH_URL = 'https://accounts.google.com/o/oauth2/v2/auth'
const TOKEN_URL = 'https://oauth2.googleapis.com/token'
const REVOKE_URL = 'https://oauth2.googleapis.com/revoke'
const USERINFO_URL = 'https://openidconnect.googleapis.com/v1/userinfo'

const b64url = (b: Buffer) => b.toString('base64url')

export const newState = () => b64url(randomBytes(32))
export function newPkce() {
  const verifier = b64url(randomBytes(32)) // 43 characters
  return { verifier, challenge: b64url(createHash('sha256').update(verifier).digest()) }
}

/**
 * Where to send the browser. With `withWrite` the extra leave-writing permission is asked for as well,
 * and Google is told to KEEP what the person already granted (incremental authorisation), so an employee
 * who only wants read-only suggestions never loses them.
 */
export function buildAuthUrl(cfg: GoogleConfig, state: string, challenge: string, withWrite = false): string {
  const q = new URLSearchParams({
    client_id: cfg.clientId,
    redirect_uri: cfg.redirectUri,
    response_type: 'code',
    scope: (withWrite ? GOOGLE_SCOPES_WITH_WRITE : GOOGLE_SCOPES).join(' '),
    access_type: 'offline',        // a refresh token, so the connection survives the 1-hour access token
    prompt: 'consent',             // always return a refresh token, also when reconnecting
    include_granted_scopes: withWrite ? 'true' : 'false',
    state,
    code_challenge: challenge,
    code_challenge_method: 'S256',
  })
  return `${AUTH_URL}?${q.toString()}`
}

export interface TokenSet {
  accessToken: string
  refreshToken: string | null
  expiresAt: Date
  scopes: string[]
}

async function post(url: string, body: URLSearchParams, f: Fetch): Promise<{ status: number; json: Record<string, unknown> }> {
  let res: Response
  try {
    res = await f(url, { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body, cache: 'no-store' })
  } catch {
    throw new GoogleError('network', 'network')
  }
  let json: Record<string, unknown> = {}
  try { json = (await res.json()) as Record<string, unknown> } catch { /* empty body */ }
  return { status: res.status, json }
}

function toTokenSet(json: Record<string, unknown>, now: Date): TokenSet {
  const access = typeof json.access_token === 'string' ? json.access_token : ''
  const expires = Number(json.expires_in)
  if (!access || !Number.isFinite(expires) || expires <= 0) throw new GoogleError('api', 'bad token response')
  return {
    accessToken: access,
    refreshToken: typeof json.refresh_token === 'string' && json.refresh_token ? json.refresh_token : null,
    expiresAt: new Date(now.getTime() + expires * 1000),
    scopes: typeof json.scope === 'string' ? json.scope.split(/\s+/).filter(Boolean) : [],
  }
}

export async function exchangeCode(cfg: GoogleConfig, code: string, verifier: string, f: Fetch = fetch, now = new Date()): Promise<TokenSet> {
  const { status, json } = await post(TOKEN_URL, new URLSearchParams({
    code, client_id: cfg.clientId, client_secret: cfg.clientSecret, redirect_uri: cfg.redirectUri,
    grant_type: 'authorization_code', code_verifier: verifier,
  }), f)
  if (status === 429) throw new GoogleError('rate_limited', 'rate limited')
  if (status >= 500) throw new GoogleError('api', 'google unavailable')
  if (status !== 200) throw new GoogleError(json.error === 'invalid_grant' ? 'revoked' : 'api', String(json.error ?? 'token exchange failed').slice(0, 60))
  return toTokenSet(json, now)
}

/** A refresh that Google refuses with invalid_grant means the person revoked access (or it expired): reconnect. */
export async function refreshAccessToken(cfg: GoogleConfig, refreshToken: string, f: Fetch = fetch, now = new Date()): Promise<TokenSet> {
  const { status, json } = await post(TOKEN_URL, new URLSearchParams({
    refresh_token: refreshToken, client_id: cfg.clientId, client_secret: cfg.clientSecret, grant_type: 'refresh_token',
  }), f)
  if (status === 429) throw new GoogleError('rate_limited', 'rate limited')
  if (status >= 500) throw new GoogleError('api', 'google unavailable')
  if (status !== 200) {
    const err = String(json.error ?? '')
    throw new GoogleError(err === 'invalid_grant' || err === 'invalid_token' ? 'revoked' : 'api', err.slice(0, 60) || 'refresh failed')
  }
  return toTokenSet(json, now) // refreshToken is null unless Google sent a new one: the caller keeps the old one
}

/** Best effort: returns whether Google accepted the revocation. Never throws. */
export async function revokeToken(token: string, f: Fetch = fetch): Promise<boolean> {
  try {
    const { status } = await post(REVOKE_URL, new URLSearchParams({ token }), f)
    return status === 200
  } catch {
    return false
  }
}

export interface GoogleAccount { subject: string; email: string }

export async function fetchAccount(accessToken: string, f: Fetch = fetch): Promise<GoogleAccount> {
  let res: Response
  try {
    res = await f(USERINFO_URL, { headers: { Authorization: `Bearer ${accessToken}` }, cache: 'no-store' })
  } catch {
    throw new GoogleError('network', 'network')
  }
  if (res.status === 401 || res.status === 403) throw new GoogleError('unauthorized', 'userinfo refused')
  if (!res.ok) throw new GoogleError('api', 'userinfo failed')
  const j = (await res.json().catch(() => ({}))) as { sub?: string; email?: string; email_verified?: boolean }
  if (!j.sub || !j.email || j.email_verified === false) throw new GoogleError('api', 'no verified account')
  return { subject: j.sub, email: j.email.toLowerCase() }
}

export const hasCalendarScope = (scopes: string[]) => scopes.includes(CALENDAR_SCOPE)
/** Did Google grant the permission needed to put approved leave in the person's own calendar? */
export const hasCalendarWriteScope = (scopes: string[]) => scopes.includes(CALENDAR_WRITE_SCOPE)
