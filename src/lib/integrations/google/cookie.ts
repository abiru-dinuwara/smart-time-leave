// The browser-side half of the OAuth state check (update 0019): an HttpOnly cookie that holds the same
// random state as the one sent to Google. The callback accepts a response only if both match.
export const STATE_COOKIE = 'stl_gcal_state'
export const STATE_COOKIE_PATH = '/api/integrations/google-calendar'
