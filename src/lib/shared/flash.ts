import { redirect } from 'next/navigation'

/** PostgREST / PostgreSQL error for an RPC the database does not have (yet). */
export const isMissingFunction = (message: string) =>
  /could not find the function.*schema cache|function .+ does not exist|PGRST202/i.test(message)

/** Turn raw database errors into something a person can act on. */
export function friendly(message: string): string {
  // Name what was refused (e.g. "permission denied for table leave_policies") so a System
  // Administrator can find the missing database permission (BUG-004 follow-up).
  const denied = message.match(/permission denied for (table|function|sequence|schema|relation|column) ([\w.]+)/i)
  if (denied) return `You are not allowed to do that (database: permission denied for ${denied[1].toLowerCase()} ${denied[2]}).`
  if (/row-level security|permission denied/i.test(message)) return 'You are not allowed to do that.'
  if (/violates check constraint .*(end_time|break_min)/i.test(message)) return 'Check the times: the end must be after the start, and the break must be shorter than the entry.'
  if (/duplicate key/i.test(message)) return 'That already exists.'
  if (/invalid input syntax/i.test(message)) return 'One of the values is not valid.'
  // The app was deployed before its database migration (e.g. update 0012 not yet applied):
  // say so plainly instead of showing a schema-cache error (update 0012).
  if (/could not find the (function|table|.+ column).*schema cache|function .+ does not exist|relation .+ does not exist|PGRST20[2-5]/i.test(message))
    return 'This action needs a database update that has not been applied yet. Ask your System Administrator to apply the latest migration.'
  return message
}

/** Redirect back to a page with a success or error message shown on it. */
export function back(path: string, kind: 'ok' | 'error', message: string): never {
  const sep = path.includes('?') ? '&' : '?'
  redirect(`${path}${sep}${kind}=${encodeURIComponent(kind === 'error' ? friendly(message) : message)}`)
}
