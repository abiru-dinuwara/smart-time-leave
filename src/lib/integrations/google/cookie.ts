// The browser-side half of the OAuth state check: an HttpOnly cookie that holds the same
// random state as the one sent to Google. The callback accepts a response only if both match.
export const STATE_COOKIE = 'stl_gcal_state'
export const STATE_COOKIE_PATH = '/api/integrations/google-calendar'

/** Remembers, across the round trip to Google, that the employee asked for approved-leave sync. */
export const LEAVE_SYNC_COOKIE = 'stl_gcal_leave'
