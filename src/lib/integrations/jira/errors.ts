// Errors from Atlassian / Jira. The messages are written for people and never contain tokens, codes,
// secrets or the raw text of an Atlassian response.
export type JiraErrorCode =
  | 'revoked'            // access was removed, or the refresh token expired / was already used
  | 'unauthorized'       // the access token was refused (refresh and retry once)
  | 'missing_permission' // the Jira permission was not granted, or the person may not use Jira on the site
  | 'no_site'            // no Jira site has been chosen yet (or the person has no Jira site)
  | 'unsupported'        // this Jira site does not support the query used (reported, nothing guessed)
  | 'too_many'           // more work than one day can safely be read in (a partial day is never imported)
  | 'cooldown'
  | 'rate_limited'
  | 'network'
  | 'api'
  | 'config'
  | 'database'
  | 'connection_changed'

export class JiraError extends Error {
  constructor(public code: JiraErrorCode, message: string, public retryAfterSeconds?: number) {
    super(message)
  }
}

export const NEEDS_RECONNECT: JiraErrorCode[] = ['revoked', 'missing_permission']

export function friendlyJiraError(code: JiraErrorCode): string {
  switch (code) {
    case 'revoked': return 'Atlassian no longer accepts the connection (access was removed or expired). Reconnect Jira from My Profile.'
    case 'unauthorized': return 'Jira refused the request. Try again; if it keeps happening, reconnect Jira from My Profile.'
    case 'missing_permission': return 'Jira access was not fully granted, or your account cannot read this Jira site. Reconnect Jira and approve the access on Atlassian’s page.'
    case 'no_site': return 'Choose your Jira site in My Profile first.'
    case 'unsupported': return 'This Jira site could not answer the question (it may not support searching by your worklogs). Nothing was imported or changed.'
    case 'too_many': return 'There is too much Jira activity on this day to read safely. Nothing was imported. Ask the System Administrator.'
    case 'cooldown': return 'Jira was checked a moment ago. Wait a few seconds and try again.'
    case 'rate_limited': return 'Jira is limiting requests right now. Wait a minute and try again.'
    case 'network': return 'Jira could not be reached. Check your connection and try again.'
    case 'config': return 'Jira is not configured on this server yet. Ask the System Administrator.'
    case 'database': return 'Jira suggestions need a database update. Ask your administrator to check updates 0020 and 0026, then retry.'
    case 'connection_changed': return 'The Jira connection changed while importing. Check Connected accounts in My Profile before importing again.'
    default: return 'Jira returned an error. Please try again in a moment.'
  }
}
