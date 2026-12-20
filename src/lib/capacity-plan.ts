// The capacity domain service (update 0023).
//
// ONE place decides what "available", "planned", "remaining", "over" and "utilisation" mean.
// The capacity matrix, the leadership dashboard and every export read these functions, so a
// number shown on one screen can never disagree with the same number on another.
//
//   scheduled  effective working minutes (personal schedule, overrides, holidays excluded)
//   leave      approved leave minutes, already capped at the scheduled minutes of the day
//   available  scheduled − leave                     (never negative)
//   planned    allocated minutes from project plans  (leave does NOT reduce the plan)
//   remaining  available − planned                   (may be negative: that is an overallocation)
//   over       max(0, planned − available)
//   allocation planned ÷ available × 100             (null when there is nothing available)
//   utilisation worked ÷ available × 100             (null when there is nothing available)
//
// Pending leave is never deducted anywhere: it may still be rejected, so it is reported as a risk.

export interface PlanRow {
  user_id: string
  full_name: string
  department: string
  role: string
  emp_no: string
  bucket_start: string
  scheduled_minutes: number
  leave_minutes: number
  pending_minutes: number
  available_minutes: number
  allocated_minutes: number
  working_days: number
  leave_days: number
}

export interface Cell {
  scheduled: number
  leave: number
  pending: number
  available: number
  planned: number
  remaining: number
  over: number
  free: number
  /** planned ÷ available, null when nothing is available that period */
  allocation: number | null
  workingDays: number
  leaveDays: number
}

export const EMPTY_CELL: Cell = {
  scheduled: 0, leave: 0, pending: 0, available: 0, planned: 0,
  remaining: 0, over: 0, free: 0, allocation: null, workingDays: 0, leaveDays: 0,
}

const num = (v: unknown) => {
  const n = Number(v ?? 0)
  return Number.isFinite(n) ? n : 0
}

/** The five formulas, in one place. Inputs are minutes; nothing here invents data. */
export function cellOf(input: {
  scheduled: number; leave: number; pending?: number; planned: number; workingDays?: number; leaveDays?: number
}): Cell {
  const scheduled = Math.max(0, num(input.scheduled))
  // a day's leave is capped at that day's scheduled minutes by the database, so this only guards
  // against a bad caller: available can never go below zero.
  const leave = Math.min(Math.max(0, num(input.leave)), scheduled)
  const available = Math.max(0, scheduled - leave)
  const planned = Math.max(0, num(input.planned))
  return {
    scheduled,
    leave,
    pending: Math.max(0, num(input.pending)),
    available,
    planned,
    remaining: available - planned,
    over: Math.max(0, planned - available),
    free: Math.max(0, available - planned),
    allocation: available > 0 ? planned / available : null,
    workingDays: Math.max(0, num(input.workingDays)),
    leaveDays: Math.max(0, num(input.leaveDays)),
  }
}

export const cellFromRow = (r: PlanRow): Cell =>
  cellOf({
    scheduled: num(r.scheduled_minutes), leave: num(r.leave_minutes), pending: num(r.pending_minutes),
    planned: num(r.allocated_minutes), workingDays: num(r.working_days), leaveDays: num(r.leave_days),
  })

/**
 * Add two cells (one person across periods, or a team within one period).
 * Overallocation is SUMMED, never recalculated from the totals: one person's spare time cannot
 * absorb another person's overload, and next week's spare time cannot absorb this week's.
 */
export function addCells(a: Cell, b: Cell): Cell {
  const available = a.available + b.available
  const planned = a.planned + b.planned
  return {
    scheduled: a.scheduled + b.scheduled,
    leave: a.leave + b.leave,
    pending: a.pending + b.pending,
    available,
    planned,
    remaining: available - planned,
    over: a.over + b.over,
    free: a.free + b.free,
    allocation: available > 0 ? planned / available : null,
    workingDays: a.workingDays + b.workingDays,
    leaveDays: a.leaveDays + b.leaveDays,
  }
}

export const sumCells = (cells: Cell[]): Cell => cells.reduce(addCells, EMPTY_CELL)

export interface PersonPlan {
  id: string
  name: string
  department: string
  role: string
  empNo: string
  cells: Map<string, Cell>
  total: Cell
}

/** Group the database rows into one row per person with one cell per period. */
export function buildMatrix(rows: PlanRow[]): { people: PersonPlan[]; buckets: string[]; totals: Map<string, Cell>; grand: Cell } {
  const people = new Map<string, PersonPlan>()
  const buckets = new Set<string>()
  const totals = new Map<string, Cell>()
  for (const r of rows) {
    const cell = cellFromRow(r)
    buckets.add(r.bucket_start)
    const p = people.get(r.user_id) ?? {
      id: r.user_id, name: r.full_name, department: r.department || 'Unassigned',
      role: r.role, empNo: r.emp_no ?? '', cells: new Map<string, Cell>(), total: EMPTY_CELL,
    }
    // the database returns one row per person per bucket; adding is safe if that ever changes
    p.cells.set(r.bucket_start, p.cells.has(r.bucket_start) ? addCells(p.cells.get(r.bucket_start)!, cell) : cell)
    p.total = addCells(p.total, cell)
    people.set(r.user_id, p)
    totals.set(r.bucket_start, addCells(totals.get(r.bucket_start) ?? EMPTY_CELL, cell))
  }
  const list = [...people.values()].sort((a, b) => a.name.localeCompare(b.name))
  return {
    people: list,
    buckets: [...buckets].sort((a, b) => a.localeCompare(b)),
    totals,
    grand: sumCells(list.map((p) => p.total)),
  }
}

// ----------------------------------------------------------------- what a cell looks like

export type CellState = 'non_working' | 'full_leave' | 'over' | 'tight' | 'free' | 'unplanned'

/**
 * The state drives BOTH the colour and the words, so the matrix never relies on colour alone:
 *   grey  non-working      no scheduled time at all that period
 *   blue  on leave         every scheduled minute is approved leave
 *   red   overallocated    planned work exceeds the available time
 *   amber nearly full      85% or more of the available time is planned
 *   green has room         planned work fits with room to spare
 */
export const TIGHT_FROM = 0.85

export function stateOf(c: Cell): CellState {
  if (c.over > 0) return 'over'
  if (c.scheduled === 0) return 'non_working'
  if (c.available === 0) return 'full_leave'
  if (c.planned === 0) return 'unplanned'
  return (c.allocation ?? 0) >= TIGHT_FROM ? 'tight' : 'free'
}

export const STATE_LABEL: Record<CellState, string> = {
  non_working: 'Non-working',
  full_leave: 'On leave',
  over: 'Overallocated',
  tight: 'Nearly full',
  free: 'Has room',
  unplanned: 'No planned work',
}

export const STATE_TONE: Record<CellState, 'grey' | 'blue' | 'red' | 'amber' | 'green'> = {
  non_working: 'grey', full_leave: 'blue', over: 'red', tight: 'amber', free: 'green', unplanned: 'green',
}

export const hours = (minutes: number) => Math.round((minutes / 60) * 10) / 10
export const pct = (ratio: number | null) => (ratio === null ? '—' : `${Math.round(ratio * 100)}%`)

/** A full sentence for screen readers and tooltips — the whole cell in words. */
export function cellSummary(c: Cell, who: string, when: string): string {
  const s = stateOf(c)
  const base = `${who}, ${when}: ${STATE_LABEL[s]}.`
  if (s === 'non_working') return `${base} No scheduled working time.`
  const parts = [`${hours(c.available)} h available of ${hours(c.scheduled)} h scheduled`]
  if (c.leave > 0) parts.push(`${hours(c.leave)} h approved leave`)
  if (c.planned > 0) parts.push(`${hours(c.planned)} h planned (${pct(c.allocation)})`)
  if (c.over > 0) parts.push(`${hours(c.over)} h more planned than available`)
  if (c.free > 0) parts.push(`${hours(c.free)} h still free`)
  if (c.pending > 0) parts.push(`${hours(c.pending)} h pending leave not yet deducted`)
  return `${base} ${parts.join(', ')}.`
}

// ----------------------------------------------------------------- utilisation

/**
 * Utilisation of a group = total worked ÷ total available. Never an average of percentages, and
 * never capped: above 100% is a real signal (overtime, or something to look into).
 * Returns null when there is no available time, so the caller shows "—" instead of a made-up 0%.
 */
export function utilisation(workedMinutes: number, availableMinutes: number): number | null {
  const available = Math.max(0, num(availableMinutes))
  if (available === 0) return null
  return Math.max(0, num(workedMinutes)) / available
}

export type UtilisationBand = 'none' | 'low' | 'healthy' | 'high' | 'over'

export function utilisationBand(ratio: number | null): UtilisationBand {
  if (ratio === null) return 'none'
  if (ratio > 1) return 'over'
  if (ratio >= 0.85) return 'high'
  if (ratio >= 0.6) return 'healthy'
  return 'low'
}

export const BAND_LABEL: Record<UtilisationBand, string> = {
  none: 'No available time',
  low: 'Below target',
  healthy: 'Healthy',
  high: 'Close to capacity',
  over: 'Above capacity',
}

/** Variance between planned effort and approved worked effort, in minutes and as a ratio. */
export function effortVariance(plannedMinutes: number, workedMinutes: number): { minutes: number; ratio: number | null } {
  const planned = Math.max(0, num(plannedMinutes))
  const worked = Math.max(0, num(workedMinutes))
  return { minutes: worked - planned, ratio: planned > 0 ? worked / planned : null }
}
