# UPDATE 0016 — Meeting suggestions on My Timesheet

Scenario line: *"Employees confirm suggested timesheets."*

## What staff see
My Timesheet → **Meetings from my calendar**
1. **Connect my calendar** (once): paste the private iCal address of your calendar.
   - Google Calendar: Settings → your calendar → Integrate calendar → *Secret address in iCal format*
   - Outlook: Settings → Calendar → Shared calendars → Publish a calendar → ICS link
2. **Load my meetings**: lists today's meetings (or the day being edited).
3. Tick the meetings that were work, choose the project for each, **Add ticked meetings**.
   They become ordinary time entries. Nothing is submitted; the person still reviews and submits the day.
4. **Disconnect my calendar** removes the stored address at any time.

## Rules the app keeps
- Every added meeting goes through the same checks as a typed entry: project assignment, overlaps,
  the 30-minute editing window, back-dating window, planned project dates.
- Meetings already logged with the same start and end are not offered again.
- Cancelled, all-day and "free" events are not suggested. Meetings are shown in company time.
- Repeats supported: daily, weekly (with weekdays), monthly; interval, until, count, excluded dates,
  single moved occurrences. Yearly repeats are not suggested.

## Security
- The address is a secret. Stored in `calendar_links`, readable and changeable **only by its owner**
  (row-level security) — not by managers, HR, CHRO or the System Administrator. Never shown back, never in the audit log.
- The server fetches it only when the person clicks *Load my meetings*; https only, no credentials in the address,
  standard port, private / internal addresses and redirects to them refused, 8 s time limit, 3 MB size limit.
- No Google or Microsoft account is linked and no calendar API is used: free, no quotas, no reviews.

## Apply
1. Back up. Run `supabase/migrations/0016_calendar_link.sql` (needs 0015). It only adds one table.
2. Deploy the app. Until step 1 is done the panel simply stays hidden; nothing else is affected.
3. Rollback (recovery only): `supabase/rollback/0016_rollback.sql`.

## Tests
`src/lib/calendar/*.test.ts` (parser, repeats, time zones, address guard) and
`supabase/tests/98_update_0016_tests.sql` (owner-only access), both part of the normal test runs.
