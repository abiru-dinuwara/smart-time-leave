# Private calendar link: copy button

The Leave in my calendar card now has a responsive Copy link button next to its read-only URL. The button uses the browser clipboard, displays Copied! with a checkmark after success, and returns to normal after two seconds. If the browser refuses clipboard access, the field is selected and manual-copy instructions appear instead.

The existing feed URL generation, token rotation/revocation, subscription instructions, privacy notice and Google Calendar synchronisation are unchanged. No new dependencies or database migration are required.

## Verify after deployment
1. Sign in as an employee, open My Leave and locate Leave in my calendar.
2. Create the calendar link if necessary, then click Copy link.
3. Verify Copied! appears briefly. Paste in a trusted private place and confirm the complete URL matches the current field.
4. At a narrow mobile width, confirm the input and button stack without horizontal scrolling.
5. With clipboard permission unavailable, confirm the selected URL and manual-copy instructions appear (never false success).
6. Generate a new link, then copy again and confirm the new URL is used. Do not share private calendar URLs.

## Test results
102 calendar/feed/Google-related unit tests passed in this workspace (including three clipboard tests). The live UI and full Next.js build remain to be checked after dependency installation.
