// Keep the UI and runner tied to the deployed schedule rather than a second hard-coded hour.
import vercel from '../../../vercel.json'

export type ReminderSchedule =
  | { kind: 'daily'; hourUTC: number; minuteUTC: number }
  | { kind: 'hourly'; minuteUTC: number }

/** Supports the daily and hourly cron expressions documented by this application. */
export function parseReminderSchedule(expression: string): ReminderSchedule {
  const match = /^(\d{1,2}) (\d{1,2}|\*) \* \* \*$/.exec(expression.trim())
  if (!match || Number(match[1]) > 59 || (match[2] !== '*' && Number(match[2]) > 23)) {
    throw new Error('Use a daily (minute hour * * *) or hourly (minute * * * *) reminders schedule.')
  }
  const minuteUTC = Number(match[1])
  return match[2] === '*' ? { kind: 'hourly', minuteUTC } : { kind: 'daily', minuteUTC, hourUTC: Number(match[2]) }
}

// The deployed cron definition is the source of truth for the schedule shown in the settings page.
const jobs = vercel.crons.filter((job) => job.path === '/api/cron/reminders')
if (jobs.length !== 1) throw new Error('Configure exactly one reminders cron in vercel.json.')
export const reminderSchedule = parseReminderSchedule(jobs[0].schedule)

/** Display the daily job's nominal time in the current organisation time zone, including DST. */
export function dailyScheduleTime(schedule: Extract<ReminderSchedule, { kind: 'daily' }>, timezone: string, now = new Date()): string {
  const at = new Date(now)
  at.setUTCHours(schedule.hourUTC, schedule.minuteUTC, 0, 0)
  try {
    return new Intl.DateTimeFormat('en-GB', { timeZone: timezone, hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).format(at)
  } catch {
    return `${String(schedule.hourUTC).padStart(2, '0')}:${String(schedule.minuteUTC).padStart(2, '0')} UTC`
  }
}
