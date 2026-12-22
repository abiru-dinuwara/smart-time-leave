/**
 * Privileged Supabase key: detection, validation and diagnostics (update 0012).
 *
 * Pure functions over an environment object, so they can be unit-tested and so the
 * real `process.env` is only read by the server-only module `admin.ts`.
 * NOTHING here ever returns, logs or formats a key value: only variable NAMES,
 * key KINDS and yes/no facts.
 *
 * Variable precedence (deterministic):
 *   1. SUPABASE_SERVICE_ROLE_KEY   (existing configuration)
 *   2. SUPABASE_SECRET_KEY         (newer Supabase "secret" API key)
 * The first variable whose value is a valid privileged key is used. If neither is
 * valid, the status describes the first one that is present.
 *
 * Common paste mistakes are tolerated, never guessed: surrounding quotes, a leading
 * "Bearer ", spaces and line breaks are removed before the key is checked.
 */

export type Env = Record<string, string | undefined>

export const KEY_VARS = ['SUPABASE_SERVICE_ROLE_KEY', 'SUPABASE_SECRET_KEY'] as const
export type KeyVar = (typeof KEY_VARS)[number]

export type KeyKind = 'secret' | 'service_role_jwt' | 'publishable' | 'anon_jwt' | 'other_jwt' | 'unrecognised'

export type AdminAuthStatus =
  | 'ok'
  | 'missing' // no privileged key variable in this deployment's runtime
  | 'invalid' // a value is present but it is not a secret / service-role key
  | 'project_mismatch' // key or server URL belongs to a different Supabase project
  | 'no_public_config' // NEXT_PUBLIC_SUPABASE_URL / publishable key missing or invalid

export interface KeyInfo {
  name: KeyVar
  kind: KeyKind
  /** Quotes, "Bearer " or whitespace had to be removed from the value. */
  cleaned: boolean
  /** Project ref inside a legacy JWT key, when present. */
  ref: string | null
}

export interface AdminDiagnostics {
  status: AdminAuthStatus
  /** Variable whose key is used (only when status is ok). */
  source: KeyVar | null
  keys: KeyInfo[]
  /** Key variables that exist in the runtime but are empty or only whitespace. */
  emptyVars: KeyVar[]
  /** Variable names that look like a mistyped privileged key (names only). */
  nearMisses: string[]
  /** A privileged key appears under a NEXT_PUBLIC_ name (would be sent to browsers if referenced). */
  publicExposure: string[]
  urlRef: string | null
  serverUrlMismatch: boolean
  deployment: { vercelEnv: string | null; commit: string | null; region: string | null }
}

/** Remove surrounding quotes, a "Bearer " prefix and any whitespace. */
export function normaliseKey(raw: string): { key: string; cleaned: boolean } {
  let k = raw.trim()
  const before = k
  if ((k.startsWith('"') && k.endsWith('"')) || (k.startsWith("'") && k.endsWith("'"))) k = k.slice(1, -1).trim()
  k = k.replace(/^bearer\s+/i, '')
  k = k.replace(/\s+/g, '')
  return { key: k, cleaned: k !== before }
}

function jwtPayload(key: string): Record<string, unknown> | null {
  const parts = key.split('.')
  if (parts.length !== 3) return null
  try {
    const json = JSON.parse(Buffer.from(parts[1], 'base64url').toString('utf8'))
    return json && typeof json === 'object' ? (json as Record<string, unknown>) : null
  } catch {
    return null
  }
}

export function classifyKey(key: string): { kind: KeyKind; ref: string | null } {
  if (key.startsWith('sb_secret_')) return { kind: 'secret', ref: null }
  if (key.startsWith('sb_publishable_')) return { kind: 'publishable', ref: null }
  const p = jwtPayload(key)
  if (!p) return { kind: 'unrecognised', ref: null }
  const ref = typeof p.ref === 'string' ? p.ref : null
  if (p.role === 'service_role') return { kind: 'service_role_jwt', ref }
  if (p.role === 'anon') return { kind: 'anon_jwt', ref }
  return { kind: 'other_jwt', ref }
}

export const isPrivileged = (kind: KeyKind) => kind === 'secret' || kind === 'service_role_jwt'

/** Project ref from https://<ref>.supabase.co (null for custom domains / local URLs). */
export function projectRef(url: string | undefined): string | null {
  if (!url) return null
  try {
    const m = /^([a-z0-9]{8,40})\.supabase\.(co|in|net)$/i.exec(new URL(url.trim()).hostname)
    return m ? m[1].toLowerCase() : null
  } catch {
    return null
  }
}

function sameOrigin(a: string, b: string): boolean {
  try {
    return new URL(a.trim()).origin === new URL(b.trim()).origin
  } catch {
    return false
  }
}

const NEAR_MISS = /(SERVICE[_-]?ROLE|SECRET[_-]?KEY|SERVICE[_-]?KEY)/i

/**
 * Full diagnosis. `publicConfigOk` / `publicUrl` come from the existing public
 * configuration check (config.ts), so both use exactly the same URL.
 */
export function diagnose(env: Env, publicConfigOk: boolean, publicUrl: string | undefined): AdminDiagnostics {
  const keys: KeyInfo[] = []
  const emptyVars: KeyVar[] = []
  for (const name of KEY_VARS) {
    const raw = env[name]
    if (raw === undefined) continue
    if (raw.trim() === '' || normaliseKey(raw).key === '') { emptyVars.push(name); continue }
    const { key, cleaned } = normaliseKey(raw)
    const { kind, ref } = classifyKey(key)
    keys.push({ name, kind, cleaned, ref })
  }

  const canonical = new Set<string>(KEY_VARS)
  const names = Object.keys(env)
  const nearMisses = names
    .filter((n) => !canonical.has(n) && (NEAR_MISS.test(n) || canonical.has(n.trim().toUpperCase())))
    .filter((n) => /SUPABASE/i.test(n) || canonical.has(n.trim().toUpperCase()) || /^\s|\s$/.test(n))
    .sort()
  const publicExposure = nearMisses.filter((n) => /^NEXT_PUBLIC_/i.test(n.trim()))

  const urlRef = projectRef(publicUrl)
  // Vercel's Supabase integration also sets SUPABASE_URL; it must be the same project.
  const serverUrl = env.SUPABASE_URL
  const serverUrlMismatch = Boolean(publicUrl && serverUrl && serverUrl.trim() !== '' && !sameOrigin(publicUrl, serverUrl))

  const deployment = {
    vercelEnv: env.VERCEL_ENV ?? null,
    commit: env.VERCEL_GIT_COMMIT_SHA ? env.VERCEL_GIT_COMMIT_SHA.slice(0, 7) : null,
    region: env.VERCEL_REGION ?? null,
  }

  const valid = keys.find((k) => isPrivileged(k.kind))
  let status: AdminAuthStatus
  if (!publicConfigOk) status = 'no_public_config'
  else if (!keys.length) status = 'missing'
  else if (!valid) status = 'invalid'
  else if (serverUrlMismatch || (valid.ref && urlRef && valid.ref !== urlRef)) status = 'project_mismatch'
  else status = 'ok'

  return { status, source: status === 'ok' && valid ? valid.name : null, keys, emptyVars, nearMisses, publicExposure, urlRef, serverUrlMismatch, deployment }
}

/** The key to use, or null. Server-only callers pass process.env. */
export function selectKey(env: Env): { name: KeyVar; key: string } | null {
  for (const name of KEY_VARS) {
    const raw = env[name]
    if (!raw || !raw.trim()) continue
    const { key } = normaliseKey(raw)
    if (isPrivileged(classifyKey(key).kind)) return { name, key }
  }
  return null
}

const KIND_LABEL: Record<KeyKind, string> = {
  secret: 'a Supabase secret key (sb_secret_…)',
  service_role_jwt: 'a legacy service_role key',
  publishable: 'the PUBLISHABLE key (public, not privileged)',
  anon_jwt: 'the legacy ANON key (public, not privileged)',
  other_jwt: 'a JWT that is not a service_role key',
  unrecognised: 'not a recognisable Supabase key',
}
export const keyKindLabel = (k: KeyKind) => KIND_LABEL[k]

/** One actionable sentence for the System Administrator. Never contains a key. */
export function statusMessage(d: AdminDiagnostics): string {
  switch (d.status) {
    case 'ok':
      return `Account creation is configured (key from ${d.source}).`
    case 'no_public_config':
      return 'Account creation is not available: NEXT_PUBLIC_SUPABASE_URL and the publishable key are not configured correctly on this server.'
    case 'missing': {
      if (d.emptyVars.length) return `Account creation is not configured: ${d.emptyVars.join(' and ')} exist${d.emptyVars.length === 1 ? 's' : ''} in this deployment but ${d.emptyVars.length === 1 ? 'is' : 'are'} EMPTY. Paste the secret key as the value, save, and redeploy.`
      const hint = d.nearMisses.length
        ? ` This deployment does have ${d.nearMisses.join(', ')} — the name must be exactly SUPABASE_SERVICE_ROLE_KEY (no NEXT_PUBLIC_ prefix, no spaces).`
        : ' Check that the variable is enabled for this environment' + (d.deployment.vercelEnv ? ` (${d.deployment.vercelEnv})` : '') + ' and that this deployment was created after it was added.'
      return `Account creation is not configured: this running deployment has no SUPABASE_SERVICE_ROLE_KEY or SUPABASE_SECRET_KEY.${hint}`
    }
    case 'invalid':
      return `Account creation is not available: ${d.keys.map((k) => `${k.name} holds ${KIND_LABEL[k.kind]}`).join('; ')}. Use the secret key from Supabase → Project Settings → API keys, then redeploy.`
    case 'project_mismatch':
      return d.serverUrlMismatch
        ? 'Account creation is not available: SUPABASE_URL and NEXT_PUBLIC_SUPABASE_URL point to different Supabase projects. Make both the same project, then redeploy.'
        : 'Account creation is not available: the privileged key belongs to a different Supabase project than NEXT_PUBLIC_SUPABASE_URL. Use the key from the same project, then redeploy.'
  }
}

// ---------------------------------------------------------------------------
// Supabase Auth admin errors → safe, specific categories
// ---------------------------------------------------------------------------
export type AuthErrorCategory =
  | 'duplicate'
  | 'weak_password'
  | 'invalid_email'
  | 'invalid_credentials'
  | 'database_refused'
  | 'rate_limited'
  | 'unreachable'
  | 'other'

/** Remove anything that looks like a key or token from a message. */
export function scrub(message: string): string {
  return message
    .replace(/sb_(secret|publishable)_[A-Za-z0-9_-]+/g, '[redacted]')
    .replace(/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/g, '[redacted]')
    .slice(0, 300)
}

export function classifyAuthError(err: { message?: string; code?: string; status?: number; name?: string } | null | undefined): AuthErrorCategory {
  if (!err) return 'other'
  const code = (err.code ?? '').toLowerCase()
  const msg = (err.message ?? '').toLowerCase()
  const name = err.name ?? ''
  if (code === 'email_exists' || code === 'user_already_exists' || /already (been )?registered|already exists/.test(msg)) return 'duplicate'
  if (code === 'weak_password' || (/password/.test(msg) && /(weak|short|at least|characters|pwned|strength)/.test(msg))) return 'weak_password'
  if (code === 'email_address_invalid' || (code === 'validation_failed' && /email/.test(msg)) || /invalid.*email|email.*invalid/.test(msg)) return 'invalid_email'
  if (err.status === 401 || err.status === 403 || code === 'not_admin' || code === 'bad_jwt' || /invalid api key|invalid jwt|unauthori[sz]ed|not allowed|user not allowed/.test(msg)) return 'invalid_credentials'
  if ((code === 'unexpected_failure' && /database/.test(msg)) || /database error/.test(msg)) return 'database_refused'
  if (err.status === 429 || /rate limit/.test(msg) || code.startsWith('over_')) return 'rate_limited'
  if (name === 'AuthRetryableFetchError' || /fetch failed|network|enotfound|econnrefused|etimedout|timeout/.test(msg) || err.status === 0) return 'unreachable'
  return 'other'
}
