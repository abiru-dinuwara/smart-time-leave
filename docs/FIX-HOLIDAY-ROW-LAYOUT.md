# Holiday removal layout fix

The Policies & Holidays list used one non-wrapping flex row for the holiday details and the removal form. When ConfirmButton displayed its long validation message, the form claimed the available width and squeezed the name/date into a narrow vertical column.

## Change

Holiday list rows now wrap. Past-date removal controls occupy their own full-width grid row beneath the holiday name/date; their validation message spans both grid columns below the input and Remove button. The reason input uses the existing Field component for a visible label and standard styling. Future holidays keep their existing confirmation action. The styles are scoped to this holiday list.

The existing historical-correction confirmation, field names and server actions are preserved.

## Apply

Deploy this updated project, or copy these two files into the matching locations in your current project and redeploy:

- src/app/globals.css
- src/app/(app)/settings/page.tsx

This UI fix needs no additional SQL migration or environment variable. The earlier M070 calendar-sync migration is retained in the project; apply it once separately if you have not already done so.

## Checks performed — 20 December 2026

- Reproduced the original layout failure in headless Chromium: triggering the missing-reason error reduced the holiday title width to zero in the original markup.
- Checked the corrected layout at viewport widths 1868, 1440, 1100, 981, 980, 768, 375 and 320 pixels.
- Verified the short holiday name/date remain readable, the controls remain beneath them, the error stays beneath the input, and the page has no horizontal overflow.
- Verified long holiday names and a 120-character unbroken name do not overflow the row.
- Verified missing-reason focus and aria-invalid state, confirmation dialog opening after a reason is supplied, cancellation, and future-holiday confirmation. These checks did not submit any deletion.
- TypeScript typecheck passed.
- All 359 existing application unit tests passed.

The browser checks used the holiday-list JSX extracted from the actual settings page, the real Field and ConfirmButton components, and the application's stylesheet, with synthetic holidays and a stub deletion callback. No signed-in production session or real holiday was changed.
