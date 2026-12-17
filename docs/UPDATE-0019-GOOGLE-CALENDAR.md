# Update 0019 — Google Calendar connection and smart timesheet suggestions

Applies to: **My Profile → Connected Accounts** (new card) and **My Timesheet → Suggested entries** (new section).
Database: **one new migration, `0019_google_calendar_timesheet_suggestions.sql`** (additive). Rollback: `supabase/rollback/0019_rollback.sql`.

> **Status:** the code, the database migration and the automated tests are complete. The integration is **not operational anywhere** until someone supplies real Google OAuth credentials (section 4) and applies the migration (section 8). Nothing in this update was deployed, and no production database was changed, by the developer. Until the four server variables are set, employees see no Google card and no Suggested entries; the manual timesheet works exactly as before.

---

## 1. What employees get

1. **My Profile → Connected Accounts → Google Calendar → Connect.** They are sent to Google's own page, sign in there and press *Allow*. They return to My Profile and see **Connected**, the Google e-mail, and the time of the last successful import. Buttons: **Reconnect** (when Google stopped accepting the connection) and **Disconnect**.
2. **My Timesheet → Get suggestions.** The app reads that day's *finished* meetings from the person's own primary calendar and lists them as cards. Nothing is saved to the timesheet yet.
3. Each card (title, source, project, date, start, end, **suggested** duration, warnings) has:
   * **Accept** — checks everything a manual entry is checked against and creates a normal **draft** entry. It is never submitted or approved automatically.
   * **Edit** — opens the usual entry fields pre-filled; saving goes through the same validation as a typed entry.
   * **Dismiss** — creates nothing and the meeting is not suggested again after a refresh or another import.

Employees who never connect Google keep using the manual timesheet, the "Meetings from my calendar" link feature (update 0016) and the Jira picker (0017) unchanged.

### How a suggestion is built (fixed rules, no AI service)

`PAY - Project Planning Meeting`, 09:00–10:30 → project **PAY**, task **Project Planning Meeting**, 09:00–10:30, **1h 30min (suggested)**, source Google Calendar, pending review.

* Duration is calculated from the calendar's start and end. The app never invents hours or a project.
* A project matches when its **code** appears in the title (upper case anywhere: `PAY`, `PAY-123`; any case as the first word followed by `-`, `:` or `|`, or inside brackets) or its **name** appears as a whole phrase. Only projects the employee may log time on are considered.
* No match → the employee picks the project. Several matches → the employee picks one of them.
* Skipped, never suggested: cancelled, declined by the employee, all-day, out of office / focus time / working location, personal (nobody else invited, or shown as "free"), not finished yet or in the future, crossing midnight, zero length. Skip counts are shown after each import.
* Warnings (shown on the card and checked again on Accept): no/ambiguous project; overlaps a timesheet entry or another suggestion; overlaps **approved leave** (Accept is refused); outside the employee's scheduled hours, on a break, or on a non-working day / holiday (review warning); meeting not accepted in the calendar; the calendar meeting changed or was cancelled after the employee decided (the timesheet entry is **never** changed automatically).

---

## 2. Privacy: what is read, what is kept, who can see it

| | |
|---|---|
| Permission asked from Google | `calendar.events.readonly` (read-only; the app cannot create, change or delete anything) plus `openid` and `email` to show which Google account is connected. |
| Calendar read | Only the person's **primary** calendar, only the day they ask for, only: event id, title, start, end, type, free/busy flag, the person's own reply, whether others are invited, last-changed time. **Not** requested: attendee e-mail addresses, descriptions, locations, meeting links, attachments. No e-mail content, browsing, screenshots, keystrokes or location. |
| When | Only when the employee presses **Get suggestions**. No background job, webhook or schedule. |
| Stored | Suggestions (title, times, matched project) and the encrypted Google tokens. |
| Who can see it | Only the employee. Managers, PMs, HR, CHRO, CEO and administrators **cannot** read connections, tokens or suggestions (row-level security, tested). A suggestion becomes visible to others only after the employee accepts it **and** it is an ordinary timesheet entry that goes through the normal submission and approval. |
| Tokens | Encrypted with AES-256-GCM using `INTEGRATION_TOKEN_ENCRYPTION_KEY`, bound to the person, kept in tables that browsers cannot read (only the server's service role can). Never sent to the browser, logged or shown in error messages. |
| Disconnect | Revokes the grant at Google (best effort), deletes the stored tokens and the unaccepted suggestions, and stops all imports. Timesheet entries already created stay exactly as they are. |

---

## 3. Files in this update

New: `supabase/migrations/0019_…sql`, `supabase/rollback/0019_rollback.sql`, `supabase/tests/101_update_0019_tests.sql`, `101_concurrency_0019.sh`, `verify_0019_supabase.sql`, `src/lib/integrations/**` (crypto, provider interface, Google OAuth / Calendar / service), `src/lib/suggestions/**` (engine, warnings, time, summary), `src/app/api/integrations/google-calendar/{authorize,callback}/route.ts`, `src/app/(app)/profile/{ConnectedAccounts.tsx,actions.ts}`, `src/app/(app)/timesheet/{SuggestionCard.tsx,SuggestionsPanel.tsx}`, `docs/UPDATE-0019-GOOGLE-CALENDAR.md`.
Changed: `profile/page.tsx`, `timesheet/page.tsx`, `timesheet/actions.ts`, `globals.css`, `.env.example`, `README.md`, `supabase/tests/run_local_tests.sh`.

---

## 4. Google Cloud setup (beginner steps)

Do this once for the whole company, with a Google account that will own the project (ideally a company account, not a personal one). Google renames menus now and then; the names below are the "Google Auth Platform" ones.

1. **Create a project.** Open <https://console.cloud.google.com/>, project picker (top bar) → **New project** → name it e.g. `Smart Time and Leave` → **Create** → make sure it is the selected project.
2. **Enable the Google Calendar API.** Menu → **APIs & Services → Library** → search **Google Calendar API** → **Enable**. (If it is not enabled, imports fail with "The Google Calendar API is not switched on".)
3. **Set up the Auth Platform (consent screen).** Menu → **Google Auth Platform** → **Get started**.
   * App name (shown to employees on Google's page), support e-mail.
   * **Audience:** choose **Internal** if every employee uses a Google Workspace account of your organisation (no verification, no test-user list, no 7-day expiry — the easiest). Otherwise choose **External**.
   * Contact e-mail → agree → **Create**.
4. **Add the scope.** **Google Auth Platform → Data Access → Add or remove scopes** → tick `.../auth/calendar.events.readonly` (and `openid`, `.../auth/userinfo.email` if not already listed) → **Update → Save**. Do **not** add any other Calendar scope.
5. **Create the OAuth client.** **Google Auth Platform → Clients → Create client** → Application type **Web application** → name `Smart Time and Leave web`.
6. **Authorized redirect URIs** (must match `GOOGLE_REDIRECT_URI` character for character — scheme, host, port, path, no trailing slash). The path is always **`/api/integrations/google-calendar/callback`**. Add every address you will use:

   | Where | Redirect URI |
   |---|---|
   | Your computer | `http://localhost:3000/api/integrations/google-calendar/callback` |
   | Production | `https://time.yourcompany.com/api/integrations/google-calendar/callback` |

   Leave "Authorized JavaScript origins" empty (the app does not use Google's browser scripts). Vercel *preview* URLs change with every deployment and cannot all be registered, so test the Google connection locally or on the production domain, not on previews.
7. **Get the Client ID and Client secret.** After **Create**, copy the **Client ID** and **Client secret** (the secret can be shown again later under the client's page; treat it like a password). Never paste them into chat, tickets, screenshots or the repository.
8. **Test users (External + Testing only).** **Google Auth Platform → Audience → Test users → Add users** → add the Google e-mail of every person who will try it (maximum 100). Anyone else gets *access_denied*. In **Testing** mode Google expires each person's authorisation after **7 days**, so people must press **Reconnect** weekly. That is fine for a pilot, not for daily use.
9. **Going live (External).** **Audience → Publish app → In production.** Because `calendar.events.readonly` is a *sensitive* scope, an app that is not verified shows the "Google hasn't verified this app" screen and is limited to 100 new users. To remove that, submit for **verification** (Google Auth Platform → Verification Center): a verified domain, privacy policy page, the justification for the scope, and a short demo video. Google's review usually takes days to weeks. Internal apps (step 3) need none of this.

## 5. Environment variables (local)

Create `.env.local` in the project root (it is git-ignored; never commit it). Add to the variables you already have:

```
SUPABASE_SERVICE_ROLE_KEY=…          # already needed for account creation / reminders
GOOGLE_CLIENT_ID=…apps.googleusercontent.com
GOOGLE_CLIENT_SECRET=…
GOOGLE_REDIRECT_URI=http://localhost:3000/api/integrations/google-calendar/callback
INTEGRATION_TOKEN_ENCRYPTION_KEY=…   # generate:  openssl rand -base64 32
```

`INTEGRATION_TOKEN_ENCRYPTION_KEY` is a key you create yourself (not from Google). Keep a copy in your password manager. If it is lost or changed, stored connections cannot be read and everyone must press **Reconnect**. Run `npm run dev` and open <http://localhost:3000>.

## 6. Vercel

Project → **Settings → Environment Variables**: add the same four `GOOGLE_*` / `INTEGRATION_TOKEN_ENCRYPTION_KEY` variables (and `SUPABASE_SERVICE_ROLE_KEY` if not there), for **Production** only to start with, set to **Sensitive**, no `NEXT_PUBLIC_` prefix. Production value of `GOOGLE_REDIRECT_URI` = your real domain from step 4.6. **Redeploy** afterwards (variables apply to new deployments only).

## 7. Order of work (safe path)

1. Back up the database (Supabase → Database → Backups, or an export).
2. Optional read-only check: run `supabase/tests/verify_0019_supabase.sql` in the SQL Editor — "prerequisites" all true, "already applied" false.
3. Apply **only** `supabase/migrations/0019_google_calendar_timesheet_suggestions.sql` as its **own run**. It is additive; it stops, changing nothing, if 0018 is missing, if it is already applied, or if a required function is missing. It never touches existing rows.
4. Run `verify_0019_supabase.sql` again — every "after" value must be true.
5. Add the environment variables (sections 5–6) and deploy this build.
6. Test with two accounts (section 9) before telling staff.

**Rollback:** deploy the previous app build first, then run `supabase/rollback/0019_rollback.sql`. It deletes stored Google tokens and connections (people reconnect later), keeps the suggestion records in a locked table `timesheet_suggestions_0019_saved` (re-applying 0019 restores them), and never touches a timesheet entry. Optionally also revoke the OAuth client in Google Cloud.

## 8. Order matters in one direction only

The new app needs 0019 (without it, My Profile shows "needs database update 0019" and Suggested entries stays hidden). The old app works fine with 0019 applied, because 0019 only adds objects.

## 9. Testing with several accounts

1. Two employees, each with a *different* Google account (add both as test users in Testing mode), both active, "personal" timesheet users, assigned to at least one project.
2. Employee A: My Profile → **Connect** → Google page → Allow → back on My Profile: **Connected**, A's Google e-mail, no last sync yet.
3. Create a finished meeting today in A's Google Calendar, titled with a project code, e.g. `<CODE> - Planning` with another person invited. Employee A: My Timesheet → **Get suggestions** → one card with project, times, "suggested" duration. Press **Get suggestions** again → still one card.
4. **Accept** → a draft entry appears; the card shows as accepted; the day is still *Draft*. Accept again (second tab) → refused, still one entry.
5. **Dismiss** another meeting; refresh and import again → not shown again.
6. Employee B (not connected): sees "Connect Google Calendar" hint only, can add entries by hand; B connects a different Google account and sees only B's meetings. A never sees B's data (and no manager can).
7. A removes the app at <https://myaccount.google.com/permissions>; A presses **Get suggestions** → "Reconnect" message and the card shows **Reconnect**. Then **Disconnect** → status *Not connected*; accepted entries are still on the timesheet.

## 10. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| No Google card on My Profile | One of the four variables (or `SUPABASE_SERVICE_ROLE_KEY`) is missing, or `GOOGLE_REDIRECT_URI` is malformed. The card text names the missing variable (never its value). Redeploy after adding. |
| Google page says **Error 400: redirect_uri_mismatch** | `GOOGLE_REDIRECT_URI` is not listed *exactly* under the client's Authorized redirect URIs (http vs https, `www`, port, trailing slash, path). Fix in Google Cloud (can take a few minutes) or the variable. Preview URLs are not registered. |
| **Error 403: access_denied** ("app has not completed verification / developer approved testers") | External app in Testing and this Google account is not in **Test users**; or the app needs verification (step 4.9). Internal apps only accept your organisation's accounts. |
| "The connection attempt could not be verified" | The attempt expired (10 min), was opened twice, was started in another browser, or cookies are blocked. Start again from My Profile. |
| "Calendar permission was not granted" | The person unticked the Calendar permission on Google's page. Reconnect and leave it ticked. |
| Suggestions say "reconnect" every ~7 days | App is in **Testing** (step 4.8). Publish it, or make it Internal. |
| "Google Calendar API is not switched on" | Step 4.2 was skipped, or done in a different project than the OAuth client. |
| "Google is limiting requests" | Wait a minute and retry. |
| Everyone must reconnect after a deploy | `INTEGRATION_TOKEN_ENCRYPTION_KEY` changed. Restore the old key, or accept the reconnect. |
| A meeting is missing | It is unfinished, all-day, declined, cancelled, out-of-office/focus time, personal (nobody invited / shown as free) or crosses midnight; see the skip counts in the import message. It must be on the **primary** calendar and start on the chosen date in the **company time zone**. |
| Accept refused: overlap | Another entry or suggestion covers those minutes (never double counted) — dismiss one or edit the times. Overlap with approved leave is refused; log only hours outside the leave. |

## 11. Automated tests and what they prove

* `npm test` — 226 tests (79 new for this update): encryption, OAuth URL / PKCE / token requests, config validation, calendar normalisation (timezone and DST, recurring instances, cancelled / declined / all-day / out-of-office / personal / future / midnight exclusions, pagination, error mapping, minimal fields), the suggestion engine, review warnings, summary text, and the **whole connect → refresh → revoke → disconnect → import flow** (invalid or replayed state, another person's callback, two employees isolated, refresh-token preservation, revoked access, missing permission, API errors).
* `supabase/tests/101_update_0019_tests.sql` — 99 database checks (privileges, row-level isolation for every role, OAuth transactions, token storage, import, duplicates, changes and cancellations after acceptance, accept / dismiss rules, overlaps, approved leave, closed editing window, unauthorised project, manual workflow without a connection, disconnect, audit) and `101_concurrency_0019.sh` (two sessions importing or accepting at the same moment → one row / one entry). `run_local_tests.sh` also proves a second run of 0019 stops, and the rollback → re-apply round trip.
* **Mocked vs real:** the Google side in the unit tests is **mocked** (fixtures and an in-memory store). No test talks to real Google, because that needs real OAuth credentials and a real calendar. The consent page, a real Google token, a real calendar and the screens in a real browser were **not** exercised. Do the checklist in section 9 once credentials exist.

## 12. Known limitations

* Imports are manual and for **one day at a time** (the day shown on My Timesheet); only the **primary** calendar.
* A meeting crossing midnight is skipped; a day with more than 2,000 events is refused rather than half-imported.
* A meeting a person created with nobody invited (or marked "free") is treated as personal and skipped.
* If an accepted suggestion's entry is later deleted by the employee, the meeting is not suggested again (the decision is remembered). Dismissed suggestions are forgotten on **Disconnect** (they may reappear after a later reconnect).
* Changing the connected Google account withdraws the pending suggestions of the old account.
* Needs `SUPABASE_SERVICE_ROLE_KEY` (or `SUPABASE_SECRET_KEY`) on the server.
* GitHub and Jira activity import and Calendar write access are **not** part of this update. `src/lib/integrations/types.ts` defines the provider-neutral `WorkActivityProvider` interface so a later provider can plug in.
