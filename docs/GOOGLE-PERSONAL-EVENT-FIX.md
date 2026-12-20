# Google event skipped as Personal: targeted correction

This source builds on the earlier suggestion-review fix, including SQL update 0026.

## What was confirmed in the code

The old normaliser used one condition for two different observations:

```ts
if (!others || e.transparency === 'transparent') { bump(skipped, 'personal'); continue }
```

That message did not tell the employee whether Google reported Free or whether the response exposed no other guest. Missing visible guest metadata also does not prove that an event is personal. An actual Busy event with another visible attendee already passes the old filter; the user's exact live payload has not been captured, so this review does not claim a confirmed Google-side cause.

Google's event reference documents `transparency`, `attendees[].self`, `attendees[].additionalGuests` and `attendeesOmitted`: https://developers.google.com/workspace/calendar/api/v3/reference/events . In particular, the API can represent additional unnamed guests and omitted attendee lists. This patch requests only the guest count in addition to the previous minimal fields. It still does not request guest emails or calendar descriptions.

## Changes

- Free events and events with no other visible guest receive separate, accurate skip messages.
- A new **Include busy events without visible guests** checkbox permits the employee to explicitly request these events for review. It is off by default, so ordinary solo/personal appointments are not automatically included.
- An event with additional unnamed guests is treated as having guests. An omitted guest list can still produce a review candidate.
- Candidates with no visible other guest carry a leading work-review notice in their suggestion description. An unknown RSVP is not incorrectly labelled organizer.
- The option passes from the timesheet form through the server action to the Google importer. For a day that already has these review cards, the checkbox starts selected so the next ordinary refresh preserves the same import choice. Unchecking it narrows that import again.
- All-day, cancelled, declined, unfinished, Free, non-meeting and app-generated absence events remain excluded even with the option enabled. Project authorization, overlap/leave validation, duplicate protection and draft-only acceptance remain in force.
- Withdrawal wording acknowledges that changing import filters can exclude a source; it does not claim the event was deleted from Google.

The new option can show personal Busy appointments as well. The employee must compare the card with the actual work, edit its description/times as needed, or dismiss it. No provider metadata verifies attendance.

## Deploy and retest

1. Deploy this complete source archive. This patch adds no SQL migration and no environment variable. Keep the previously applied updates, including 0026. If 0026 was not applied, follow `UPDATE-0026-GOOGLE-SUGGESTIONS.md` first.
2. Refresh the app. Open **My Timesheet** and select the event's date.
3. Select **Google Calendar** and **Include busy events without visible guests**.
4. Click **Get Suggestions**. A completed Busy 09:00–10:30 event should now become a 90-minute review card even if no guest metadata was exposed. Select an assigned project if no title match exists.
5. Verify the details and accept only actual worked time. Accept creates an ordinary draft; submission remains a separate action.
6. If feedback instead says **marked Free in Google Calendar**, the importer received a Free flag. Compare the connected Google account, primary calendar, selected event/date and the saved Busy setting. The new option deliberately does not bypass an explicit Free flag. If the exact original event is still missing, capture the new summary message; the old ambiguous Personal message is no longer used by this importer.

## Verification

369 automated unit tests passed. New tests cover missing/empty/self-only attendee arrays, the optional import, unnamed additional guests, omitted lists, excluded-event guards, separate summary messages, review text, and the importer-to-suggestion 90-minute flow with repeat-import duplicate protection. TypeScript and the production Next.js build passed.

Current logs are under `docs/testing/personal-event-fix/`. Earlier database evidence under `docs/testing/suggestions/` belongs to the preceding 0026 change; no database code was modified by this patch. The tests use Google response fixtures. This is not a live Google-account or deployed-browser verification, and the five manual test cases are not marked Pass by this report.
