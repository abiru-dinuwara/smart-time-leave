// Email (Resend) and Slack delivery for reminders. Pure functions over fetch, so they can
// be tested without a network. No key or token is ever logged or returned.

export type Env = Record<string, string | undefined>
export type Fetch = typeof fetch

export interface ChannelConfig {
  email: { ready: boolean; from: string | null; missing: string[] }
  slack: { mode: 'bot' | 'webhook' | 'none'; missing: string[] }
  appUrl: string | null
  cronSecret: boolean
}

const EMAIL_RE = /^[^\s@<>]+@[^\s@<>]+\.[^\s@<>]+$/
const nonEmpty = (v: string | undefined) => (v && v.trim() ? v.trim() : null)

/** What this deployment can send with (names only; values never leave the server). */
export function channelConfig(env: Env): ChannelConfig {
  const resend = nonEmpty(env.RESEND_API_KEY)
  const from = nonEmpty(env.REMINDER_FROM_EMAIL)
  // "Name <address>" or a bare address
  const fromOk = from !== null && EMAIL_RE.test(from.replace(/^.*<([^>]+)>\s*$/, '$1'))
  const bot = nonEmpty(env.SLACK_BOT_TOKEN)
  const hook = nonEmpty(env.SLACK_WEBHOOK_URL)
  const url = nonEmpty(env.APP_URL)
  return {
    email: {
      ready: Boolean(resend && fromOk),
      from: fromOk ? from : null,
      missing: [...(resend ? [] : ['RESEND_API_KEY']), ...(fromOk ? [] : ['REMINDER_FROM_EMAIL'])],
    },
    slack: {
      mode: bot && bot.startsWith('xoxb-') ? 'bot' : hook && /^https:\/\/hooks\.slack\.com\//.test(hook) ? 'webhook' : 'none',
      missing: bot || hook ? [] : ['SLACK_BOT_TOKEN or SLACK_WEBHOOK_URL'],
    },
    appUrl: url && /^https?:\/\/[^\s]+$/.test(url) ? url.replace(/\/+$/, '') : null,
    cronSecret: Boolean(nonEmpty(env.CRON_SECRET)),
  }
}

export const absolute = (appUrl: string | null, link: string) => (appUrl ? `${appUrl}${link}` : null)

export async function sendEmail(
  f: Fetch,
  env: Env,
  msg: { to: string; subject: string; text: string; link: string | null },
): Promise<{ ok: boolean; detail: string }> {
  const cfg = channelConfig(env)
  if (!cfg.email.ready || !cfg.email.from) return { ok: false, detail: 'Email is not configured' }
  if (!EMAIL_RE.test(msg.to)) return { ok: false, detail: 'No valid email address' }
  const body = msg.link ? `${msg.text}\n\nOpen: ${msg.link}` : msg.text
  try {
    const res = await f('https://api.resend.com/emails', {
      method: 'POST',
      headers: { Authorization: `Bearer ${env.RESEND_API_KEY!.trim()}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ from: cfg.email.from, to: [msg.to], subject: msg.subject, text: body }),
    })
    if (res.ok) return { ok: true, detail: 'Email sent' }
    return { ok: false, detail: `Email refused (HTTP ${res.status})` }
  } catch {
    return { ok: false, detail: 'Email service could not be reached' }
  }
}

/** Direct message to the Slack user with this email address (bot token with users:read.email + chat:write). */
export async function sendSlackDM(f: Fetch, env: Env, email: string, text: string): Promise<{ ok: boolean; detail: string }> {
  const token = env.SLACK_BOT_TOKEN?.trim()
  if (!token) return { ok: false, detail: 'Slack is not configured' }
  try {
    const look = await f(`https://slack.com/api/users.lookupByEmail?email=${encodeURIComponent(email)}`, { headers: { Authorization: `Bearer ${token}` } })
    const user = (await look.json()) as { ok: boolean; error?: string; user?: { id: string } }
    if (!user.ok || !user.user) return { ok: false, detail: user.error === 'users_not_found' ? 'No Slack user with this email' : `Slack lookup failed (${user.error ?? 'error'})` }
    const post = await f('https://slack.com/api/chat.postMessage', {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json; charset=utf-8' },
      body: JSON.stringify({ channel: user.user.id, text }),
    })
    const r = (await post.json()) as { ok: boolean; error?: string }
    return r.ok ? { ok: true, detail: 'Slack message sent' } : { ok: false, detail: `Slack refused the message (${r.error ?? 'error'})` }
  } catch {
    return { ok: false, detail: 'Slack could not be reached' }
  }
}

/** One summary to a channel (incoming webhook). Counts only — never names, so nobody is singled out in public. */
export async function sendSlackSummary(f: Fetch, env: Env, text: string): Promise<{ ok: boolean; detail: string }> {
  const hook = env.SLACK_WEBHOOK_URL?.trim()
  if (!hook) return { ok: false, detail: 'Slack is not configured' }
  try {
    const res = await f(hook, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ text }) })
    return res.ok ? { ok: true, detail: 'Slack summary posted' } : { ok: false, detail: `Slack refused the summary (HTTP ${res.status})` }
  } catch {
    return { ok: false, detail: 'Slack could not be reached' }
  }
}
