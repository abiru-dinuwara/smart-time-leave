// The approved-leave calendar worker (update 0022).
//
// The database holds a durable outbox: one row per approved leave DAY saying whether an event must
// exist ('present') or be gone ('absent'). This worker claims due rows, talks to Google, and reports
// each outcome back. It is written against a small Store interface and an injectable fetch, so the
// whole flow is tested without Google or a database.
//
// Rules that must never be broken:
//   * it is called after a leave approval or cancellation has already been committed, never inside it;
//   * a Google failure changes nothing about the leave itself — it only sets the row for a later retry;
//   * nothing is ever created for an employee who did not switch the feature on and grant the permission.
import { GoogleError } from './errors'
import { deleteLeaveEvent, insertLeaveEvent, patchLeaveEvent, type LeaveEventJob } from './leave-events'
import { getAccessToken, type Deps } from './service'

export interface ClaimedJob extends LeaveEventJob {
  userId: string
  leaveSession: 'full' | 'AM' | 'PM'
  desiredState: 'present' | 'absent'
  googleEventId: string | null
  attempts: number
}

export interface CompleteArgs {
  id: string
  ok: boolean
  eventId?: string | null
  error?: string
  retryable?: boolean
  reconnect?: boolean
}

export interface LeaveCalendarStore {
  claim(limit: number, userId: string | null): Promise<ClaimedJob[]>
  complete(a: CompleteArgs): Promise<string>
  /** Google refused the write permission: record that it is no longer granted. */
  clearWritePermission(userId: string): Promise<void>
}

export interface RunResult {
  claimed: number
  created: number
  updated: number
  deleted: number
  retrying: number
  failed: number
}

/** Google's answer turned into: is it worth trying again, and does the person have to reconnect? */
export function classify(e: unknown): { code: string; retryable: boolean; reconnect: boolean; permission: boolean } {
  if (e instanceof GoogleError) {
    switch (e.code) {
      case 'revoked':
      case 'unauthorized':      return { code: 'revoked', retryable: false, reconnect: true, permission: false }
      case 'missing_permission':return { code: 'missing_permission', retryable: false, reconnect: false, permission: true }
      case 'api_disabled':      return { code: 'api_disabled', retryable: true, reconnect: false, permission: false }
      case 'rate_limited':      return { code: 'rate_limited', retryable: true, reconnect: false, permission: false }
      case 'network':           return { code: 'network', retryable: true, reconnect: false, permission: false }
      default:                  return { code: e.code, retryable: true, reconnect: false, permission: false }
    }
  }
  return { code: 'error', retryable: true, reconnect: false, permission: false }
}

/**
 * Do the due work. `userId` limits the run to one employee (used right after their leave is decided and
 * when they press "Retry sync"); without it every employee's due days are processed (the daily sweep).
 */
export async function runLeaveCalendarJobs(
  d: Deps, store: LeaveCalendarStore, o: { userId?: string | null; limit?: number; appUrl?: string } = {},
): Promise<RunResult> {
  const r: RunResult = { claimed: 0, created: 0, updated: 0, deleted: 0, retrying: 0, failed: 0 }
  const jobs = await store.claim(Math.max(1, Math.min(o.limit ?? 25, 100)), o.userId ?? null)
  r.claimed = jobs.length
  if (!jobs.length) return r

  // group by employee: one access token per person, however many days they have
  const byUser = new Map<string, ClaimedJob[]>()
  for (const j of jobs) byUser.set(j.userId, [...(byUser.get(j.userId) ?? []), j])

  for (const [userId, list] of byUser) {
    let token: string
    try {
      token = (await getAccessToken(d, userId)).token
    } catch (e) {
      const c = classify(e)
      for (const j of list) {
        await store.complete({ id: j.id, ok: false, error: c.code, retryable: c.retryable, reconnect: c.reconnect })
        if (c.retryable) r.retrying++; else r.failed++
      }
      continue
    }
    for (const j of list) {
      try {
        // Google can refuse a locally unexpired access token. Refresh once, then retry
        // only the API operation (never a database completion that may already have committed).
        const write = async () => {
          if (j.desiredState === 'absent') {
            if (j.googleEventId) await deleteLeaveEvent(token, j.googleEventId, d.fetch)
            return { ok: true } as const
          }
          // Reuse the saved event id when updating a leave day instead of inserting another event.
          return j.googleEventId
            ? patchLeaveEvent(token, j.googleEventId, j, d.fetch, o.appUrl)
            : insertLeaveEvent(token, j, d.fetch, o.appUrl)
        }
        let out
        try { out = await write() } catch (error) {
          if (!(error instanceof GoogleError) || error.code !== 'unauthorized') throw error
          token = (await getAccessToken(d, userId, true)).token
          out = await write()
        }
        await store.complete({ id: j.id, ...out })
        if (j.desiredState === 'absent') r.deleted++
        else if (j.googleEventId) r.updated++
        else r.created++
      } catch (e) {
        const c = classify(e)
        if (c.permission) await store.clearWritePermission(userId)
        await store.complete({ id: j.id, ok: false, error: c.code, retryable: c.retryable, reconnect: c.reconnect })
        if (c.retryable) r.retrying++; else r.failed++
      }
    }
  }
  return r
}

// what the employee is shown

export type LeaveSyncState =
  | 'disabled' | 'permission_required' | 'not_connected' | 'pending' | 'synced' | 'failed' | 'cancellation_synced' | 'reconnect' | 'left_behind'

export interface LeaveSyncRow {
  work_date: string
  desired_state: 'present' | 'absent'
  sync_status: 'pending' | 'working' | 'synced' | 'failed' | 'orphaned'
  google_event_id: string | null
}

export interface ConnectionState {
  connected: boolean
  needsReconnect: boolean
  leaveSyncEnabled: boolean
  writeGranted: boolean
}

/** One plain state for one leave request, from its day rows and the state of the connection. */
export function leaveSyncState(rows: LeaveSyncRow[], c: ConnectionState): LeaveSyncState | null {
  if (!rows.length) {
    if (!c.connected) return 'not_connected'
    if (c.needsReconnect) return 'reconnect'
    if (c.leaveSyncEnabled && !c.writeGranted) return 'permission_required'
    return c.leaveSyncEnabled && c.writeGranted ? null : 'disabled'
  }
  if (rows.some((x) => x.sync_status === 'orphaned')) return 'left_behind'
  if (!c.connected) return 'not_connected'
  if (c.needsReconnect && rows.some((x) => x.sync_status !== 'synced')) return 'reconnect'
  if (!c.writeGranted && rows.some((x) => x.sync_status !== 'synced')) return 'permission_required'
  if (rows.some((x) => x.sync_status === 'failed')) return 'failed'
  if (rows.some((x) => x.sync_status === 'pending' || x.sync_status === 'working')) return 'pending'
  // everything settled
  return rows.every((x) => x.desired_state === 'absent') ? 'cancellation_synced' : 'synced'
}

export const LEAVE_SYNC_TEXT: Record<LeaveSyncState, string> = {
  disabled: 'Calendar sync off',
  permission_required: 'Google Calendar write permission required',
  not_connected: 'Google Calendar not connected',
  pending: 'Calendar sync pending',
  synced: 'Synced to Google Calendar',
  failed: 'Calendar sync failed',
  cancellation_synced: 'Removed from Google Calendar',
  reconnect: 'Calendar connection expired. Reconnect to retry.',
  left_behind: 'Still in Google Calendar — remove it there',
}
