// The browser-side half of the OAuth state check (update 0020): an HttpOnly cookie that holds the same
// random state as the one sent to Atlassian. The callback accepts a response only if both match.
export const STATE_COOKIE = 'stl_jira_state'
export const STATE_COOKIE_PATH = '/api/integrations/jira'
