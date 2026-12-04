#!/usr/bin/env node
// =====================================================================
// Provision the primary System Administrator (UPDATE 0010).
//
// TRUSTED OPERATOR TOOL. Run it from your own machine, never from the browser
// and never from the deployed app. It needs the project's SERVICE-ROLE (secret)
// key, read from the environment only. Nothing is written to disk.
//
//   SUPABASE_URL=https://<project>.supabase.co \
//   SUPABASE_SERVICE_ROLE_KEY=<service role / sb_secret_ key> \
//   node scripts/provision-admin.mjs                      # preflight only (default, changes nothing)
//   node scripts/provision-admin.mjs --apply              # create (if missing) + provision
//   node scripts/provision-admin.mjs --apply --confirm-existing   # account already has history
//
// Options:
//   --email <address>     default admin@gmail.com
//   --name <full name>    default "System Administrator"
//   --note <text>         who approved this (ticket / name), stored in the audit log
//   --apply               actually make changes (otherwise: preflight report only)
//   --confirm-existing    the Auth account already exists with history and you have
//                         verified it belongs to the intended administrator
//
// What --apply does:
//   1. If no Supabase Auth account exists for the email: when the organisation's
//      allowed-email-domain rule would refuse it, grants a single-use, 15-minute
//      sign-up exception for THIS address only; then creates the Auth account with
//      a password you type (hidden, entered twice, never stored or logged).
//   2. If the account already exists: keeps its user id and its password untouched.
//   3. Calls public.operator_provision_admin(): role admin, active, tracks_time
//      false, no approver. Audited. Refuses (changing nothing) when the account
//      has history and --confirm-existing was not given, or when it has unresolved
//      personal requests.
// =====================================================================
import { createClient } from '@supabase/supabase-js'
import readline from 'node:readline'

function arg(name, fallback) {
  const i = process.argv.indexOf(`--${name}`)
  return i > -1 && process.argv[i + 1] && !process.argv[i + 1].startsWith('--') ? process.argv[i + 1] : fallback
}
const flag = (name) => process.argv.includes(`--${name}`)

const email = String(arg('email', 'admin@gmail.com')).trim().toLowerCase()
const fullName = String(arg('name', 'System Administrator')).trim()
const note = String(arg('note', '')).trim()
const apply = flag('apply')
const confirmExisting = flag('confirm-existing')

const url = (process.env.SUPABASE_URL || process.env.NEXT_PUBLIC_SUPABASE_URL || '').trim()
const key = (process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SUPABASE_SECRET_KEY || '').trim()

function fail(msg) {
  console.error(`\n✖ ${msg}\n`)
  process.exit(1)
}

if (!url || !key) fail('Set SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY in the environment (never commit them).')
if (key.startsWith('sb_publishable_')) fail('That is the public (publishable) key. This tool needs the service-role / secret key.')
if (!key.startsWith('sb_secret_')) {
  try {
    const role = JSON.parse(Buffer.from(key.split('.')[1] ?? '', 'base64url').toString()).role
    if (role !== 'service_role') fail(`That key has role "${role}". This tool needs the service-role key.`)
  } catch {
    fail('The key is not a valid Supabase service-role key.')
  }
}
if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) fail('Enter a valid --email.')

const supabase = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } })

function ask(question, { hidden = false } = {}) {
  return new Promise((resolve) => {
    const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: true })
    if (hidden) {
      rl._writeToOutput = (s) => {
        if (s.includes(question)) rl.output.write(s)
        else rl.output.write('')
      }
    }
    rl.question(question, (answer) => {
      rl.close()
      if (hidden) process.stdout.write('\n')
      resolve(answer)
    })
  })
}

async function preflight() {
  const { data, error } = await supabase.rpc('admin_provisioning_preflight', { p_email: email })
  if (error) fail(`Preflight failed: ${error.message}\nIs migration 0010 applied to this project?`)
  console.log(`\nPreflight for ${email} on ${new URL(url).host}`)
  for (const row of data) console.log(`  ${row.ok ? '✔' : '✖'} ${row.check_name}${row.detail ? ` — ${row.detail}` : ''}`)
  return data
}

async function findAuthUser() {
  // listUsers is paged; scan until found (operator tool, small projects)
  for (let page = 1; page < 200; page++) {
    const { data, error } = await supabase.auth.admin.listUsers({ page, perPage: 200 })
    if (error) fail(`Could not list Auth users: ${error.message}`)
    const hit = data.users.find((u) => (u.email ?? '').toLowerCase() === email)
    if (hit) return hit
    if (data.users.length < 200) return null
  }
  return null
}

async function main() {
  const report = await preflight()
  if (!apply) {
    console.log('\nNo changes made. Re-run with --apply to provision.\n')
    return
  }
  if (!process.stdin.isTTY) fail('--apply must be run interactively (it asks for confirmation).')

  const host = new URL(url).host
  const typed = await ask(`\nType the project host (${host}) to confirm changes to this project: `)
  if (typed.trim() !== host) fail('Confirmation did not match. Nothing was changed.')

  let user = await findAuthUser()
  if (!user) {
    const domainRow = report.find((r) => r.check_name.startsWith('Allowed email domain'))
    if (domainRow && !domainRow.ok) {
      const { error } = await supabase.rpc('operator_allow_signup', {
        p_email: email,
        p_purpose: `Primary System Administrator provisioning${note ? ` — ${note}` : ''}`,
        p_valid_for: '15 minutes',
      })
      if (error) fail(`Could not grant the sign-up exception: ${error.message}`)
      console.log('  ✔ Single-use sign-up exception granted for this address (15 minutes).')
    }
    const pw1 = await ask('Initial password for the administrator (hidden, min 12 characters): ', { hidden: true })
    if (pw1.length < 12) fail('Use at least 12 characters. Nothing was changed.')
    const pw2 = await ask('Repeat the password: ', { hidden: true })
    if (pw1 !== pw2) fail('The passwords do not match. Nothing was changed.')
    const { data, error } = await supabase.auth.admin.createUser({
      email,
      password: pw1,
      email_confirm: true,
      user_metadata: { full_name: fullName },
    })
    if (error) fail(`Could not create the Auth account: ${error.message}`)
    user = data.user
    console.log(`  ✔ Supabase Auth account created (${user.id}).`)
  } else {
    console.log(`  • Existing Auth account kept as-is (${user.id}); its password is not changed.`)
  }

  const { data: id, error } = await supabase.rpc('operator_provision_admin', {
    p_email: email,
    p_full_name: fullName,
    p_confirm_existing: confirmExisting,
    p_note: note,
  })
  if (error) fail(`Provisioning refused: ${error.message}`)
  console.log(`  ✔ ${email} is an active System Administrator (profile ${id}).`)
  await preflight()
  console.log('\nDone. Sign in at the app with this email. Store the password in your password manager.\n')
}

main().catch((e) => fail(e instanceof Error ? e.message : String(e)))
