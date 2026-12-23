import type { TeamAvailabilityRow } from './types'

type Availability = Pick<TeamAvailabilityRow, 'working_minutes'|'available_minutes'|'full_leave'|'am_leave'|'pm_leave'|'holiday'|'non_working'>
export function availabilityState(row: Availability | undefined): 'unknown'|'nonworking'|'away'|'partial'|'available' {
  // Missing schedule data must not be displayed as an employee being available or on leave.
  if (!row) return 'unknown'
  // A non-working day takes precedence over absence, including a holiday with zero scheduled minutes.
  if (row.holiday || row.non_working || row.working_minutes <= 0) return 'nonworking'
  if (row.full_leave || row.available_minutes <= 0) return 'away'
  if (row.am_leave || row.pm_leave || row.available_minutes < row.working_minutes) return 'partial'
  return 'available'
}
