'use server'

import { requirePersonalWorkflow } from '@/lib/access/auth'
import { runAssist, type AssistDeps, type AssistResponse } from '@/lib/leave-assist/assist'
import { AssistUnavailableError } from '@/lib/leave-assist/errors'
import { deadlineEventId, milestoneEventId, type DatedEvent, type ProjectRef } from '@/lib/leave-assist/events'
import { isMilestoneKind } from '@/lib/projects/milestones'

/** How far ahead the assistant looks (days). The manual leave form accepts any date the database allows. */
const WINDOW_DAYS = 730

type P = { id: string; code: string; name: string; deadline: string | null; status: string }
type M = { id: string; project_id: string; name: string; kind: string; milestone_date: string }

/**
 * Leave assistant: reads a plain-language request and returns exact dates, a question or a refusal.
 * It SAVES NOTHING — the result only pre-fills the normal leave form, which the employee reviews and
 * submits with saveLeave; the approver is then chosen by the database as always.
 *
 * Everything it relies on is read on the server for the logged-in user, never taken from the browser:
 *   - working days, holidays, today and the leave allowances: leave_assist_calendar() (uses the same
 *     get_employee_work_schedule / holiday tables as the leave workflow)
 *   - the final day count and each calendar year's balance: leave_request_preview(), the function the
 *     leave form's own preview uses
 *   - project deadlines and milestones: only projects the employee is assigned to or manages, read
 *     under the database's row-level security
 * If any of these can't be read the answer is an error that says so — never a guess.
 *
 * `answers` are the replies to earlier questions. They are only used with the `answersKey` returned
 * together with those questions; if the request text changed in between, they are refused.
 */
export async function interpretLeave(text: string, answers?: unknown, answersKey?: string): Promise<AssistResponse> {
  const { supabase, profile } = await requirePersonalWorkflow()

  const deps: AssistDeps = {
    async loadCalendar() {
      const { data, error } = await supabase.rpc('leave_assist_calendar', { p_days: WINDOW_DAYS })
      if (error) throw new AssistUnavailableError(`Your working schedule could not be loaded (${error.message}), so I can't work out dates reliably. You can still fill in the leave form below.`, 'calendar')
      return data
    },

    async loadProjects(today) {
      const [memberRes, pmRes] = await Promise.all([
        supabase
          .from('project_members')
          .select('project:projects!project_id(id, code, name, deadline, status)')
          .eq('employee_id', profile.id)
          .eq('active', true),
        supabase.from('projects').select('id, code, name, deadline, status').eq('pm_id', profile.id),
      ])
      if (memberRes.error || pmRes.error) throw new AssistUnavailableError('Your projects could not be loaded.', 'events')

      const projects = new Map<string, P>()
      for (const row of (memberRes.data ?? []) as unknown as { project: P | P[] | null }[]) {
        const p = Array.isArray(row.project) ? row.project[0] : row.project
        if (p) projects.set(p.id, p)
      }
      for (const p of (pmRes.data ?? []) as P[]) projects.set(p.id, p)
      const active = Array.from(projects.values()).filter((p) => p.status === 'active')

      let milestones: M[] = []
      if (active.length > 0) {
        const { data, error } = await supabase
          .from('project_milestones')
          .select('id, project_id, name, kind, milestone_date')
          .in('project_id', active.map((p) => p.id))
          .gte('milestone_date', today)
        if (error) throw new AssistUnavailableError('Project milestones could not be loaded.', 'events')
        milestones = (data ?? []) as M[]
      }

      const refs: ProjectRef[] = active.map((p) => ({ id: p.id, code: p.code, name: p.name }))
      const byId = new Map(active.map((p) => [p.id, p]))
      const events: DatedEvent[] = []
      for (const p of active) {
        if (p.deadline && p.deadline >= today) {
          events.push({ id: deadlineEventId(p.id), projectId: p.id, code: p.code, projectName: p.name, kind: 'deadline', name: 'Project deadline', date: p.deadline })
        }
      }
      for (const m of milestones) {
        const p = byId.get(m.project_id)
        if (!p || !isMilestoneKind(m.kind)) continue
        events.push({ id: milestoneEventId(m.id), projectId: p.id, code: p.code, projectName: p.name, kind: m.kind, name: m.name, date: m.milestone_date })
      }
      events.sort((a, b) => a.date.localeCompare(b.date) || a.code.localeCompare(b.code))
      return { projects: refs, events }
    },

    async loadPreview(draft) {
      const { data, error } = await supabase.rpc('leave_request_preview', {
        p_type: draft.type, p_start: draft.start_date, p_end: draft.end_date, p_half: draft.half, p_exclude: null,
      })
      if (error) throw new AssistUnavailableError(`Your leave balance could not be checked (${error.message}), so I can't confirm these dates. You can still fill in the leave form below.`, 'balance')
      return data
    },
  }

  return runAssist({ text, answers, answersKey }, deps)
}
