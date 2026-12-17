# Update 0020 — Jira Cloud connection and smart timesheet suggestions

Employees connect their **own** Jira Cloud account (Atlassian OAuth 2.0, 3LO, read-only) from **My Profile → Connected Accounts**, next to Google Calendar. "Get Suggestions" on the timesheet then offers draft entries from Jira worklogs and Jira activity, alongside Google Calendar suggestions. Nothing is written to Jira, and nothing becomes a timesheet entry until the employee accepts it as a draft.

## What it does

| Source | What is imported | Duration |
|---|---|---|
| Jira worklog (`worklog`) | The employee's own worklogs: start + time spent, end = start + duration | Taken from the worklog |
| Jira activity (`activity`) | Issues where the employee made a status transition that day (own transitions only) | **Requires employee confirmation** — hours are never invented |

- Project mapping: a project manager maps a Jira site + project key to an internal project (Project page → Jira mapping). A Jira key maps to one project only. Unmapped Jira work is still suggested, but with no project preselected.
- Duplicate protection: stable ids scoped to user + provider + Jira site (`worklog:<id>`, `activity:<issueId>:<date>`); re-sync never creates duplicates, and accepted/dismissed items are not resurrected.
- Overlap warnings: Jira vs Google Calendar, vs manual entries, vs approved leave. Confirmed/approved timesheets are never changed.
- Privacy: tokens are AES-256-GCM encrypted (bound to user + provider); only the connecting employee can see their raw suggestions; managers/HR/admins cannot read tokens or private suggestions.

## Atlassian app setup (done once by the app owner)

Developer console → **Create → OAuth 2.0 integration**, name "Smart Time & Leave".

1. **Permissions**: add *Jira API* → `read:jira-work`, `read:jira-user`; add *User identity API* → `read:me`. (`offline_access` is requested in the authorize URL.)
2. **Authorization → OAuth 2.0 (3LO) → Add**, Callback URLs (one per line):
   - `https://smart-time-leave.vercel.app/api/integrations/jira/callback`
   - `http://localhost:3000/api/integrations/jira/callback`
3. **Settings**: copy the **Client ID** and **Secret** (use the copy buttons; never paste them into chat, tickets or commits).
4. **Distribution** (only needed so employees other than the app owner/contributors can connect): see "Sharing" below.

### Sharing — open item

Atlassian lets only the app owner and its **Contributors** install an unshared app. To let all employees connect, set Distribution to *Sharing*. Atlassian then asks "Does your app store personal data?". This app stores the Atlassian `accountId` and Jira issue titles → the honest answer is **Yes**, and Atlassian then requires you to confirm the **Personal Data Reporting API** is implemented. **It is not implemented in this update.** Do not tick that box until it is. Until then, add colleagues as Contributors (Contributors page) or implement the reporting API first.

## Environment variables (server-side only — never `NEXT_PUBLIC_`)

| Name | Value |
|---|---|
| `JIRA_OAUTH_CLIENT_ID` | Client ID from Settings |
| `JIRA_OAUTH_CLIENT_SECRET` | Secret from Settings |
| `JIRA_OAUTH_REDIRECT_URI` | `https://smart-time-leave.vercel.app/api/integrations/jira/callback` |

Reused from 0019: `INTEGRATION_TOKEN_ENCRYPTION_KEY`, `SUPABASE_SERVICE_ROLE_KEY`. Local: put the same names in `.env.local` (git-ignored) with `http://localhost:3000/...` as the redirect URI. `.env.example` has placeholders only. These are unrelated to the old `JIRA_SITE_URL/EMAIL/API_TOKEN` project-picker variables.

## Database

- Migration: `supabase/migrations/0020_jira_timesheet_suggestions.sql` (additive; needs 0019; stops if already applied).
- Rollback: `supabase/rollback/0020_rollback.sql` (removes Jira connections/credentials and Jira suggestions; mappings are kept in `jira_project_mappings_0020_saved`; Google data and all timesheet entries are untouched).
- Procedure: back up → apply only 0020 → verify RLS/privileges → deploy.

## Tests (local PostgreSQL 16 + unit tests)

- Full DB suite incl. fresh install through 0020: passed. 0020 SQL tests: 83/83. Concurrency (parallel accept/sync): 5/5. Rollback → re-apply round trip and "second run stops": passed.
- `npx tsc --noEmit`: clean. Unit tests: all pass (OAuth URL/state, token exchange/refresh/revoked, Jira API parsing and pagination, worklog/activity mapping, summaries, warnings). `next build`: succeeds.
- Mocked HTTP tests do **not** prove the real Atlassian OAuth flow works.

## Known limits (honest list)

- Real Jira end-to-end (connect, import from a live site) must be done by a person with a Jira account; it has not been run by automation.
- `worklogAuthor = currentUser()` JQL and changelog completeness are per Atlassian docs and unverified against a live site.
- Atlassian has no token-revoke endpoint: Disconnect deletes the stored credentials; users can also remove the app at id.atlassian.com → connected apps.
- Refresh tokens rotate; a revoked/expired one puts the card into "Reconnect".
- PKCE is not documented by Atlassian 3LO and is not used; state is single-use, hashed, user-bound, 10-minute TTL, plus an HttpOnly cookie.
- A project manager needs their own Jira connection to pick a site when mapping.
- An activity item is omitted when a worklog exists for the same issue and day.
- Personal Data Reporting API not implemented (see Sharing).
