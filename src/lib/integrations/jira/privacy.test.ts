// Tests of the Atlassian Personal Data Reporting logic with a MOCKED Atlassian and an in-memory store.
// They prove OUR behaviour (batching, closed -> erase, updated -> refresh or erase, rate limits); they are not a
// test against the real Atlassian reporting resource.
import test from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes } from 'node:crypto'
import { ctx, encrypt } from '../crypto'
import type { Deps, Store, TokenRow } from './service'
import { reportAccounts, runPrivacyCycle, REPORT_BATCH, REPORT_URL, type PrivacyAccount, type PrivacyStore } from './privacy'

const KEY = randomBytes(32)
const CFG = { clientId: 'cid', clientSecret: 'secret', redirectUri: 'http://localhost/cb' }
const NOW = new Date('2026-12-17T10:00:00Z')

function mkDeps(users: Record<string, { token: string; status?: 'active' | 'needs_reconnect' }>, fetchImpl: typeof fetch): Deps {
  const store = {
    async tokensGet(user: string): Promise<TokenRow | null> {
      const u = users[user]
      if (!u) return null
      return { connectionId: `c-${user}`, email: `${user}@x.test`, status: u.status ?? 'active', encryptedAccess: encrypt(u.token, ctx(user, 'jira', 'access'), KEY), encryptedRefresh: null, expiresAt: new Date(NOW.getTime() + 3600_000) }
    },
  } as unknown as Store
  return { store, cfg: CFG, key: KEY, fetch: fetchImpl, now: () => NOW }
}

class MemPrivacy implements PrivacyStore {
  erased: string[] = []; refreshedTo = new Map<string, string>(); audits: string[] = []
  constructor(public rows: PrivacyAccount[]) {}
  async listAccounts() { return this.rows }
  async erase(u: string) { this.erased.push(u); return true }
  async refreshed(u: string, e: string) { this.refreshedTo.set(u, e); return true }
  async audit(a: string, d: string) { this.audits.push(`${a}|${d}`) }
}
const acct = (n: number, at = '2026-01-01T00:00:00Z'): PrivacyAccount => ({ userId: `u${n}`, accountId: `acc-${n}`, refreshedAt: new Date(at) })
const res = (status: number, body?: unknown, headers: Record<string, string> = {}) => new Response(body === undefined ? null : JSON.stringify(body), { status, headers })

test('reportAccounts: sends the documented request and maps 204 / 200 / 429 / errors', async () => {
  let seen: { url: string; init: RequestInit } | null = null
  const f = (async (url: string, init: RequestInit) => { seen = { url, init }; return res(200, { accounts: [{ accountId: 'a', status: 'closed' }, { accountId: 'b', status: 'updated' }, { accountId: 'c', status: 'weird' }] }) }) as unknown as typeof fetch
  const r = await reportAccounts('tok', [{ accountId: 'a', updatedAt: new Date('2026-01-01T00:00:00Z') }], f)
  assert.equal(seen!.url, REPORT_URL)
  assert.equal(seen!.init.method, 'POST')
  assert.equal((seen!.init.headers as Record<string, string>).Authorization, 'Bearer tok')
  assert.deepEqual(JSON.parse(String(seen!.init.body)), { accounts: [{ accountId: 'a', updatedAt: '2026-01-01T00:00:00.000Z' }] })
  assert.deepEqual(r, { kind: 'actions', actions: [{ accountId: 'a', status: 'closed' }, { accountId: 'b', status: 'updated' }] })
  const one = [{ accountId: 'a', updatedAt: NOW }]
  assert.deepEqual(await reportAccounts('t', one, (async () => res(204)) as unknown as typeof fetch), { kind: 'none' })
  assert.deepEqual(await reportAccounts('t', one, (async () => res(429, {}, { 'retry-after': '30' })) as unknown as typeof fetch), { kind: 'rate_limited', retryAfterSeconds: 30 })
  assert.deepEqual(await reportAccounts('t', one, (async () => res(500)) as unknown as typeof fetch), { kind: 'error', status: 500 })
  assert.deepEqual(await reportAccounts('t', one, (async () => { throw new Error('down') }) as unknown as typeof fetch), { kind: 'error', status: 0 })
  assert.deepEqual(await reportAccounts('t', [], (async () => { throw new Error('must not be called') }) as unknown as typeof fetch), { kind: 'none' })
  await assert.rejects(reportAccounts('t', Array.from({ length: REPORT_BATCH + 1 }, (_, i) => ({ accountId: String(i), updatedAt: NOW })), f))
})

test('cycle: nobody connected -> nothing is called', async () => {
  const d = mkDeps({}, (async () => { throw new Error('no calls expected') }) as unknown as typeof fetch)
  const s = await runPrivacyCycle(d, new MemPrivacy([]))
  assert.equal(s.accounts, 0); assert.equal(s.stopped, null)
})

test('cycle: closed account is erased, others untouched, nothing personal is audited', async () => {
  const calls: unknown[] = []
  const f = (async (url: string, init: RequestInit) => { calls.push(JSON.parse(String(init.body))); return res(200, { accounts: [{ accountId: 'acc-2', status: 'closed' }] }) }) as unknown as typeof fetch
  const d = mkDeps({ u1: { token: 't1' }, u2: { token: 't2' } }, f)
  const ps = new MemPrivacy([acct(1), acct(2)])
  const s = await runPrivacyCycle(d, ps)
  assert.deepEqual(ps.erased, ['u2'])
  assert.equal(s.closedErased, 1); assert.equal(s.reported, 2)
  assert.equal(calls.length, 1)
  assert.ok(ps.audits.every((a) => !/acc-|@x\.test/.test(a)), 'audit text holds no account id or e-mail')
  assert.ok(ps.audits.some((a) => a.startsWith('Jira personal data report|')))
})

test('cycle: updated account is refreshed with the person\'s own token', async () => {
  const f = (async (url: string, init?: RequestInit) => {
    if (String(url).endsWith('/app/report-accounts/')) return res(200, { accounts: [{ accountId: 'acc-1', status: 'updated' }] })
    if (String(url).endsWith('/me')) { assert.equal((init?.headers as Record<string, string>).Authorization, 'Bearer t1'); return res(200, { account_id: 'acc-1', email: 'New.Mail@x.test', name: 'N' }) }
    throw new Error('unexpected ' + url)
  }) as unknown as typeof fetch
  const d = mkDeps({ u1: { token: 't1' } }, f)
  const ps = new MemPrivacy([acct(1)])
  const s = await runPrivacyCycle(d, ps)
  assert.equal(s.updatedRefreshed, 1); assert.equal(ps.refreshedTo.get('u1'), 'new.mail@x.test'); assert.deepEqual(ps.erased, [])
})

test('cycle: updated account that cannot be refreshed (access removed / other account) is erased', async () => {
  const f = (async (url: string) => String(url).endsWith('/app/report-accounts/') ? res(200, { accounts: [{ accountId: 'acc-1', status: 'updated' }, { accountId: 'acc-2', status: 'updated' }] }) : res(200, { account_id: 'someone-else', email: 'x@x.test' })) as unknown as typeof fetch
  const d = mkDeps({ u1: { token: 't1' }, u2: { token: 't2', status: 'needs_reconnect' } }, f)
  const ps = new MemPrivacy([acct(1), acct(2)])
  // u2 cannot give a token for the reporter either; u1 can
  const s = await runPrivacyCycle(d, ps)
  assert.deepEqual(ps.erased.sort(), ['u1', 'u2'])
  assert.equal(s.updatedErased, 2); assert.equal(s.updatedRefreshed, 0)
})

test('cycle: batches of 90, oldest time per account, rate limit stops and reports nothing as done', async () => {
  const rows = Array.from({ length: 200 }, (_, i) => acct(i))
  rows.push({ userId: 'dup', accountId: 'acc-0', refreshedAt: new Date('2025-06-01T00:00:00Z') }) // same Atlassian account twice: oldest time
  const sizes: number[] = []; let first: { accounts: { accountId: string; updatedAt: string }[] } | null = null
  const f = (async (url: string, init: RequestInit) => { const b = JSON.parse(String(init.body)); sizes.push(b.accounts.length); first ??= b; return res(204) }) as unknown as typeof fetch
  const users: Record<string, { token: string }> = {}; for (const r of rows) users[r.userId] = { token: 't' }
  const ps = new MemPrivacy(rows)
  const s = await runPrivacyCycle(mkDeps(users, f), ps)
  assert.deepEqual(sizes, [90, 90, 20]); assert.equal(s.reported, 200)
  assert.equal(first!.accounts.find((a) => a.accountId === 'acc-0')!.updatedAt, '2025-06-01T00:00:00.000Z')

  let n = 0
  const limited = (async () => (++n === 1 ? res(204) : res(429, {}, { 'retry-after': '60' }))) as unknown as typeof fetch
  const ps2 = new MemPrivacy(rows)
  const s2 = await runPrivacyCycle(mkDeps(users, limited), ps2)
  assert.equal(s2.stopped, 'rate_limited'); assert.equal(s2.reported, 90)
  assert.ok(!ps2.audits.some((a) => a.startsWith('Jira personal data report|')), 'an unfinished run is not recorded as a completed report')
})

test('cycle: no usable token -> stops without calling Atlassian', async () => {
  const d = mkDeps({ u1: { token: 't', status: 'needs_reconnect' } }, (async () => { throw new Error('no calls expected') }) as unknown as typeof fetch)
  const s = await runPrivacyCycle(d, new MemPrivacy([acct(1)]))
  assert.equal(s.stopped, 'no_token')
})
