// The browser-side half of the OAuth state check (update 0019): an HttpOnly cookie that holds the same
// random state as the one sent to Google. The callback accepts a response only if both match.
export const STATE_COOKIE = 'stl_gcal_state'
export const STATE_COOKIE_PATH = '/api/integrations/google-calendar'

/** Remembers, across the round trip to Google, that the employee asked for approved-leave sync (update 0022). */
export const LEAVE_SYNC_COOKIE = 'stl_gcal_leave'
