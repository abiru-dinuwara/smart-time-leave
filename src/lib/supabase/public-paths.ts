// Pages that must open without a login session.
//  * /login and /auth/signout: the sign-in flow itself.
//  * /privacy (update 0019): Google's consent screen needs a public privacy policy page.
//  * /api/cron/*: scheduled jobs, which check CRON_SECRET themselves (update 0015).
//  * /feeds/*: private calendar feeds, read by calendar apps; the secret token is the key (update 0017).
// Everything else requires a signed-in user.
const EXACT = new Set(['/login', '/auth/signout', '/privacy'])
const PREFIXES = ['/api/cron/', '/feeds/']

export function isPublicPath(path: string): boolean {
  return EXACT.has(path) || PREFIXES.some((p) => path.startsWith(p))
}
