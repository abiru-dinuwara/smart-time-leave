# Update 0006 — Leave assistant ("Describe your leave")

> **Superseded in part by update 0018 (see `docs/UPDATE-0018.md`).** The assistant now uses the employee's own working schedule and the database's per-year leave preview instead of a Monday–Friday assumption and a single balance, handles reversed date ranges explicitly, and reads release dates from project milestones rather than the deadline. The text below describes the original update 0006 behaviour; where it differs ("No database migration", Monday–Friday, balance, "release = deadline"), update 0018 is authoritative.

**No database migration.** Uses existing tables and functions: `holidays`, `leave_balance()`, `projects`, `project_members`.

## What it does

On **My Leave → + New leave request** there is now an optional box above the form. The employee types something like:

- `annual leave next Friday`
- `2 days after the PAY deadline`
- `sick leave tomorrow afternoon`

The assistant gives one of three answers:

| Outcome | When | What the employee sees |
|---|---|---|
| **Suggest and confirm** | The dates can be worked out exactly | The exact dates, the day count and the balance impact. **Use these dates** copies them into the normal form. |
| **Ask** | Something is missing or could mean more than one thing | One-tap choices (leave type, which of two dates, how many days, which project) or a date picker. |
| **Refuse** | It can't be done | The reason and a suggested alternative. |

It **saves nothing**. The employee still checks the form, writes a reason and presses **Submit request**. `saveLeave` and the database triggers run every check as before, so an unclear request can never reach an approver.

## Date rules

- "Friday" / "this Friday" = the soonest Friday (today included).
- "next Friday" = the Friday of **next calendar week** (weeks run Monday–Sunday). If the coming Friday is different, it is offered as "Did you mean …?".
- A date without a year = this year, or next year if it has already passed (the employee is told).
- `11/12` could be 11 December or 12 November → the assistant asks, unless only one of the two is in the future.
- "a couple of days" / "a few days" → the assistant asks for the exact number.
- "after / before / on the deadline (release, launch, go-live, delivery, handover)" → the deadline of one of the employee's **own** active projects (as a member or as the PM). It asks which project if more than one fits, and asks for a date if none does.
- No length given → 1 working day, shown before the form is filled.
- Weekends and company holidays are skipped. A start date on one of them → the assistant offers the next working day.
- Past dates and recurring requests ("every Friday") are refused.
- Balance: uses `leave_balance()` (next year's balance for requests that start next year). Types with no limit are not checked.
- "Today" is the company time zone date from `org_settings`, worked out on the server.

## Files

| File | Change |
|---|---|
| `src/lib/leave-assist/parse.ts` | New: the rules (pure functions, no database access) |
| `src/lib/leave-assist/dates.ts` | New: working-day helpers |
| `src/lib/leave-assist/parse.test.ts` | New: 22 tests |
| `src/app/(app)/leave/assist-actions.ts` | New: server action `interpretLeave`, which loads holidays, balance and project deadlines |
| `src/app/(app)/leave/LeaveAssistant.tsx` | New: the "Describe your leave" box |
| `src/app/(app)/leave/NewLeave.tsx` | New: assistant + pre-filled `LeaveForm` |
| `src/app/(app)/leave/page.tsx` | Changed: uses `NewLeave` for new requests (editing is unchanged) |

## Testing

```bash
npm install
npm run typecheck
npx tsx --test src/lib/leave-assist/parse.test.ts
```

Manual checks: try each example above, a request on 25 December, `every Friday`, more days than your balance, and `after the deadline` with zero, one and two projects.
