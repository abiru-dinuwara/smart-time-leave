import type { AppContext } from './auth'

export interface ProjectEffortRow {
  project_id: string; code: string; project_name: string; project_status: string; pm_name: string
  start_date: string | null; deadline: string | null; employee_id: string | null; employee_name: string
  department: string | null; team_status: string; planned_minutes: number
  approved_minutes: number; pending_minutes: number; draft_minutes: number
}

export async function fetchProjectEffort(supabase: AppContext['supabase'], from: string, to: string, project: string | null = null) {
  const rows: ProjectEffortRow[] = []
  // PostgREST's default maximum row count is not a report total.
  for (let start = 0; ; start += 500) {
    const { data, error } = await supabase.rpc('project_effort_detail', { p_from: from, p_to: to, p_project: project }).range(start, start + 499)
    if (error) return { rows: [], error: error.message }
    const page = (data ?? []) as ProjectEffortRow[]
    rows.push(...page)
    if (page.length < 500) return { rows, error: null }
  }
}

export function effortTotals(rows: ProjectEffortRow[]) {
  // Keep approved, pending and draft effort separate so reports do not treat unreviewed time as confirmed.
  return rows.reduce((out, r) => ({
    planned: out.planned + Number(r.planned_minutes),
    approved: out.approved + Number(r.approved_minutes),
    pending: out.pending + Number(r.pending_minutes),
    draft: out.draft + Number(r.draft_minutes),
  }), { planned: 0, approved: 0, pending: 0, draft: 0 })
}

/** The lifetime estimate is not a completion percentage or an employee allocation. */
export function budgetSummary(budget: number, prior: number, approved: number, pending: number) {
  const used = prior + approved
  return { used, pending, remaining: budget > 0 ? budget - used : null, ratio: budget > 0 ? used / budget : null }
}

export function signedEffort(minutes: number, format: (n: number) => string) {
  return minutes === 0 ? format(0) : (minutes > 0 ? '+' : '−') + format(Math.abs(minutes))
}

export async function fetchExecutiveEffort(supabase: AppContext['supabase'], args: Record<string, unknown>) {
  const rows: Record<string, unknown>[] = []
  for (let start=0; ;start+=500) {
    const {data,error} = await supabase.rpc('executive_project_effort',args).range(start,start+499)
    if (error) return { data: [], error }
    const page = (data ?? []) as Record<string, unknown>[]
    rows.push(...page)
    if (page.length < 500) return { data: rows, error: null }
  }
}

export interface AllocationTotal {
  project_id: string
  allocation_id: string
  employee_id: string
  planned_minutes: number
  future_minutes: number
  scheduled_minutes: number
  available_minutes: number | null
  working_days: number
  from_date: string
  to_date: string
}

export async function fetchAllocationTotals(supabase: AppContext['supabase'], project: string | null = null) {
  const rows: AllocationTotal[] = []
  for (let start=0; ; start+=500) {
    const {data,error} = await supabase.rpc('project_allocation_totals',{p_project:project}).range(start,start+499)
    if (error) return { rows: [], error: error.message }
    const page=(data??[]) as AllocationTotal[]
    rows.push(...page)
    if(page.length<500) return { rows, error:null }
  }
}

export function allocationTotals(rows: AllocationTotal[]) {
  return rows.reduce((t,r)=>({planned:t.planned+Number(r.planned_minutes),future:t.future+Number(r.future_minutes)}), {planned:0,future:0})
}

/** The fixed budget is never mutated by saving or ending a plan. Prior hours are outside these allocations. */
export function allocationBudget(budgetHours:number,priorHours:number,allocatedMinutes:number) {
  return { unallocated:budgetHours > 0 ? Math.round((budgetHours-priorHours)*60)-allocatedMinutes : null }
}

/** Same reconciliation as the automatic planner. Preserve historical plans and actual effort without double subtraction. */
export function planReconciliation(budgetHours:number,priorHours:number,approvedHours:number,plan:{planned:number;future:number}) {
  // Use minutes for reconciliation. Take the larger of past planned and approved effort rather than counting both.
  const used=Math.round(priorHours*60)+Math.max(plan.planned-plan.future,Math.round(approvedHours*60))+plan.future
  const delta=Math.round(budgetHours*60)-used
  return {unscheduled:Math.max(0,delta),over:Math.max(0,-delta)}
}
