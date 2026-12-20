// Errors from Google. The messages are written for people and never contain tokens, codes,
// secrets or the raw text of a Google response.
export type GoogleErrorCode =
  | 'revoked'            // the person removed access, or the refresh token expired / was revoked
  | 'unauthorized'       // the access token was refused (refresh and retry once)
  | 'missing_permission' // the Calendar permission was not granted
  | 'api_disabled'       // the Google Calendar API is not enabled in the Google Cloud project
  | 'rate_limited'
  | 'network'
  | 'api'
  | 'config'
  | 'database'
  | 'connection_changed'

export class GoogleError extends Error {
  constructor(public code: GoogleErrorCode, message: string) {
    super(message)
  }
}

export const NEEDS_RECONNECT: GoogleErrorCode[] = ['revoked', 'missing_permission']

export function friendlyGoogleError(code: GoogleErrorCode): string {
  switch (code) {
    case 'revoked': return 'Google no longer accepts the connection (access was removed or expired). Reconnect Google Calendar from My Profile.'
    case 'unauthorized': return 'Google refused the request. Try again; if it keeps happening, reconnect Google Calendar from My Profile.'
    case 'missing_permission': return 'Google Calendar access was not fully granted. Reconnect and tick the calendar permission on Google’s page.'
    case 'api_disabled': return 'The Google Calendar API is not switched on for this application’s Google Cloud project. Ask the System Administrator.'
    case 'rate_limited': return 'Google is limiting requests right now. Wait a minute and try again.'
    case 'network': return 'Google could not be reached. Check your connection and try again.'
    case 'config': return 'Google Calendar is not configured on this server yet. Ask the System Administrator.'
    case 'database': return 'Google Calendar suggestions need a database update. Ask your administrator to check updates 0019, 0020 and 0026, then retry.'
    case 'connection_changed': return 'The Google Calendar connection changed while importing. Check Connected accounts in My Profile before importing again.'
    default: return 'Google returned an error. Please try again in a moment.'
  }
}
