#!/usr/bin/env node
// =====================================================================
// Verify in-app account creation against a REAL Supabase project (update 0012).
//
// TRUSTED OPERATOR TOOL for STAGING. Run it from your own machine with the SAME
// values the deployment uses. Keys are read from the environment only and are
// never printed. Default mode changes nothing.
//
//   NEXT_PUBLIC_SUPABASE_URL=https://<project>.supabase.co \
//   NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY=<publishable key> \
//   SUPABASE_SERVICE_ROLE_KEY=<secret / service_role key> \
//   node scripts/verify-account-creation.mjs                       # checks only, changes nothing
//   node scripts/verify-account-creation.mjs --create-test-user qa.tmp@yourdomain.com
//
// --create-test-user <email> (staging): creates a temporary sign-in exactly like the
// app (auth.admin.createUser, email confirmed, name metadata only), checks that the
// database created its Employee profile, signs in AS that user with the publishable
// key, reads its own profile under RLS, then deletes ONLY that temporary user.
// It refuses an email that already exists. The random password is never printed.
// =====================================================================
import { createClient } from '@supabase/supabase-js'
import { randomBytes } from 'node:crypto'

const argIndex = process.argv.indexOf('--create-test-user')
const testEmail = argIndex > -1 ? String(process.argv[argIndex + 1] ?? '').trim().toLowerCase() : ''

const clean = (v) => {
  let k = String(v ?? '').trim()
  if ((k.startsWith('"') && k.endsWith('"')) || (k.startsWith("'") && k.endsWith("'"))) k = k.slice(1, -1)
  return k.replace(/^bearer\s+/i, '').replace(/\s+/g, '')
}
const kind = (k) => {
  if (k.startsWith('sb_secret_')) return { kind: 'secret' }
  if (k.startsWith('sb_publishable_')) return { kind: 'publishable' }
  try {
    const p = JSON.parse(Buffer.from(k.split('.')[1] ?? '', 'base64url').toString())
    return { kind: p.role === 'service_role' ? 'service_role_jwt' : p.role === 'anon' ? 'anon_jwt' : 'other_jwt', ref: p.ref ?? null }
  } catch {
    return { kind: 'unrecognised' }
  }
}
let failures = 0
const ok = (m) => console.log(`  ✔ ${m}`)
const bad = (m) => { failures++; console.log(`  ✖ ${m}`) }
const stop = (m) => { bad(m); console.log(`\nResult: FAILED (${failures} problem${failures === 1 ? '' : 's'})\n`); process.exit(1) }

const url = String(process.env.NEXT_PUBLIC_SUPABASE_URL || process.env.SUPABASE_URL || '').trim()
const pub = clean(process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY || process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY)
const keyVar = ['SUPABASE_SERVICE_ROLE_KEY', 'SUPABASE_SECRET_KEY'].find((n) => ['secret', 'service_role_jwt'].includes(kind(clean(process.env[n])).kind))
const key = keyVar ? clean(process.env[keyVar]) : ''

console.log('\nAccount-creation configuration')
if (!url) stop('NEXT_PUBLIC_SUPABASE_URL is not set.')
let ref = null
try { ref = /^([a-z0-9]+)\.supabase\.(co|in|net)$/i.exec(new URL(url).hostname)?.[1] ?? null } catch { stop('NEXT_PUBLIC_SUPABASE_URL is not a valid URL.') }
ok(`Project URL host: ${new URL(url).host}`)
if (process.env.SUPABASE_URL && process.env.NEXT_PUBLIC_SUPABASE_URL && new URL(process.env.SUPABASE_URL).origin !== new URL(process.env.NEXT_PUBLIC_SUPABASE_URL).origin) bad('SUPABASE_URL and NEXT_PUBLIC_SUPABASE_URL are different projects.')
if (!pub) bad('NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY is not set (needed for the sign-in check).')
else if (!['publishable', 'anon_jwt'].includes(kind(pub).kind)) bad(`The public key is ${kind(pub).kind}, not a publishable / anon key.`)
else ok(`Public key kind: ${kind(pub).kind}`)
for (const n of ['SUPABASE_SERVICE_ROLE_KEY', 'SUPABASE_SECRET_KEY']) {
  if (process.env[n] === undefined) console.log(`  · ${n}: not set`)
  else console.log(`  · ${n}: set — ${kind(clean(process.env[n])).kind}`)
}
for (const n of Object.keys(process.env).filter((n) => /SUPABASE/i.test(n) && /(SERVICE_?ROLE|SECRET_?KEY)/i.test(n) && !['SUPABASE_SERVICE_ROLE_KEY', 'SUPABASE_SECRET_KEY'].includes(n))) {
  bad(`Variable ${JSON.stringify(n)} looks like a privileged key under the wrong name${/^NEXT_PUBLIC_/i.test(n) ? ' — and NEXT_PUBLIC_ exposes it to browsers: remove it and rotate the key' : ''}.`)
}
if (!keyVar) stop('No valid privileged key in SUPABASE_SERVICE_ROLE_KEY or SUPABASE_SECRET_KEY.')
ok(`Privileged key from ${keyVar} (${kind(key).kind})`)
const keyRef = kind(key).ref
if (keyRef && ref && keyRef !== ref) stop(`The legacy key belongs to project ${keyRef}, not ${ref}.`)

const opts = { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } }
const admin = createClient(url, key, opts).auth.admin
const probe = await admin.listUsers({ page: 1, perPage: 1 })
if (probe.error) stop(`Supabase Authentication rejected the key or is unreachable: ${probe.error.status ?? ''} ${probe.error.message}`)
ok('Supabase Authentication accepts the privileged key (live check).')

if (!testEmail) {
  console.log(`\nResult: ${failures ? `FAILED (${failures})` : 'configuration OK'} — run with --create-test-user <email> on STAGING for a full round trip.\n`)
  process.exit(failures ? 1 : 0)
}

console.log(`\nRound trip with temporary user ${testEmail}`)
if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(testEmail)) stop('Give a valid email after --create-test-user.')
const password = randomBytes(18).toString('base64url') + 'A1!'
const created = await admin.createUser({ email: testEmail, password, email_confirm: true, user_metadata: { full_name: 'Account creation check (temporary)' } })
if (created.error || !created.data?.user) stop(`createUser failed: ${created.error?.status ?? ''} ${created.error?.code ?? ''} ${created.error?.message ?? 'no user returned'} (an existing email is refused and left untouched)`)
const uid = created.data.user.id
ok('Supabase Auth user created (email confirmed).')
try {
  const user = createClient(url, pub, opts)
  const signIn = await user.auth.signInWithPassword({ email: testEmail, password })
  if (signIn.error) bad(`The new user could not sign in: ${signIn.error.message}`)
  else {
    ok('The new user signed in with the publishable key.')
    const { data: me, error } = await user.from('profiles').select('id, role, active, manager_id').eq('id', uid).maybeSingle()
    if (error) bad(`Reading the new profile under RLS failed: ${error.message}`)
    else if (!me) bad('No profile row: the sign-up trigger did not create it (are migrations 0001–0012 applied to THIS project?).')
    else if (me.role !== 'employee') bad(`The new profile has role ${me.role}; it must start as employee.`)
    else ok(`Profile created by the database: role employee, ${me.active ? 'active' : 'inactive'}, ${me.manager_id ? 'approver set' : 'no approver yet'}.`)
    await user.auth.signOut()
  }
} finally {
  const del = await admin.deleteUser(uid)
  if (del.error) bad(`Could not delete the temporary user ${testEmail} (${del.error.message}) — remove it in People Management or Supabase.`)
  else ok('Temporary user deleted (only the one created by this check).')
}
console.log(`\nResult: ${failures ? `FAILED (${failures} problem${failures === 1 ? '' : 's'})` : 'account creation works end to end at the Supabase level'}\n`)
process.exit(failures ? 1 : 0)
