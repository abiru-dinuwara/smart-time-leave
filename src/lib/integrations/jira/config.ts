// Jira Cloud OAuth 2.0 (3LO) configuration (update 0020). Server-side only: never import this from a client component.
//
// One Atlassian OAuth app ("Smart Time & Leave") serves the whole application; every employee connects their
// own Atlassian account to it. These variables are deliberately not the same as the older optional JIRA_SITE_URL /
// JIRA_EMAIL / JIRA_API_TOKEN (the company-wide issue picker): that one uses a shared API token, this one never does.
// All values are read only from server environment variables (never NEXT_PUBLIC_).
import { encryptionConfigured } from '../crypto'

export const JIRA_CALLBACK_PATH = '/api/integrations/jira/callback'
export const JIRA_AUTHORIZE_PATH = '/api/integrations/jira/authorize'

/**
 * The minimum: read Jira issues and worklogs, read the Jira user, read the Atlassian profile (to show which account is
 * connected), and offline_access so a refresh token is issued (access tokens last one hour). No write scope exists here.
 */
export const JIRA_SCOPES = ['read:jira-work', 'read:jira-user', 'read:me', 'offline_access'] as const
export const JIRA_WORK_SCOPE = 'read:jira-work'

export interface JiraConfig {
  clientId: string
  clientSecret: string
  redirectUri: string
}

export type Env = Record<string, string | undefined>

export type JiraConfigStatus =
  | { ok: true; config: JiraConfig }
  | { ok: false; missing: string[]; problem?: string }

/** Names only: never the values. */
export function jiraConfigStatus(env: Env): JiraConfigStatus {
  const get = (k: string) => env[k]?.trim() ?? ''
  const missing = ['JIRA_OAUTH_CLIENT_ID', 'JIRA_OAUTH_CLIENT_SECRET', 'JIRA_OAUTH_REDIRECT_URI'].filter((k) => !get(k))
  if (!encryptionConfigured(env.INTEGRATION_TOKEN_ENCRYPTION_KEY)) missing.push('INTEGRATION_TOKEN_ENCRYPTION_KEY')
  if (!env.SUPABASE_SERVICE_ROLE_KEY?.trim() && !env.SUPABASE_SECRET_KEY?.trim()) missing.push('SUPABASE_SERVICE_ROLE_KEY')
  if (missing.length) return { ok: false, missing }

  let uri: URL
  try {
    uri = new URL(get('JIRA_OAUTH_REDIRECT_URI'))
  } catch {
    return { ok: false, missing: [], problem: 'JIRA_OAUTH_REDIRECT_URI is not a valid address.' }
  }
  const local = uri.hostname === 'localhost' || uri.hostname === '127.0.0.1'
  if (uri.protocol !== 'https:' && !(local && uri.protocol === 'http:'))
    return { ok: false, missing: [], problem: 'JIRA_OAUTH_REDIRECT_URI must start with https:// (http:// is only allowed for localhost).' }
  if (uri.pathname !== JIRA_CALLBACK_PATH || uri.search || uri.hash)
    return { ok: false, missing: [], problem: `JIRA_OAUTH_REDIRECT_URI must end with ${JIRA_CALLBACK_PATH} and have no query string.` }
  return { ok: true, config: { clientId: get('JIRA_OAUTH_CLIENT_ID'), clientSecret: get('JIRA_OAUTH_CLIENT_SECRET'), redirectUri: uri.toString() } }
}
