# UPDATE 0017 — Add to calendar, leave feed and Jira task picker

## 1. Add to calendar (My Leave)
- Under every **approved** leave that has not ended: **Add to calendar: Google · Outlook · .ics file**.
  Each opens the person's own calendar with an all-day "Out of office: Annual leave" event. No account is linked.
- **Leave in my calendar** card (My Leave → Overview): **Create my calendar link**. The person pastes it once into
  Google Calendar (*Other calendars + → From URL*), Outlook (*Subscribe from web*) or Apple Calendar.
  It then shows their approved and pending leave (pending marked "awaiting approval") and company holidays,
  and refreshes by itself every few hours.
- Privacy: the feed shows leave dates and type only — never the reason, decision notes, or anyone else's leave.
  The link is a long secret; **Create a new link** makes the old one stop; **Turn the link off** removes it.
  Only the owner can see their link in the app (row-level security). A deactivated account's link stops working.
- Database: migration `0017_calendar_feed.sql` (needs 0016). Until it is applied the card stays hidden.
  Rollback (recovery only): `supabase/rollback/0017_rollback.sql`.

## 2. Jira task picker (My Timesheet)
- When the administrator sets `JIRA_SITE_URL`, `JIRA_EMAIL` and `JIRA_API_TOKEN` in Vercel, the entry form shows
  **Pick from Jira**: type an issue key or words, click an issue, and "ABC-123 Issue title" fills the Task box.
  The person can still edit the text. Nothing is written to Jira; nothing is stored in the database.
- Staff enter no Jira password or token. The token lives only in the server environment and is never sent to the browser.
  Use a Jira account that can only browse the projects people log time against; searches run as that account.
- Not set up → the picker is simply not shown.

## Tests
`src/lib/calendar/events.test.ts`, `src/lib/jira.test.ts`, and `supabase/tests/99_update_0017_tests.sql`
(feed contents, privacy, wrong / replaced / switched-off tokens, owner-only access).
Not tested against a real Jira site or real calendar apps (no access from the build environment).
