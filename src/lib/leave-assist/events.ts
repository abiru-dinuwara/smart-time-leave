// Dated project events the assistant can count from ("2 days after the PAY release").
//
// Two different things, never mixed up:
//   deadline   — projects.deadline, the project's planned finish. Exists for most projects.
//   milestones — project_milestones rows a project manager entered (release, launch, go-live,
//                delivery, handover, other). A release date is only ever a real release row.
//
// The assistant never turns a deadline into a release (or the other way round), and never invents
// a date. If the event asked for does not exist it says so and asks.

import type { ISODate } from './dates'
import { MILESTONE_KIND_LABEL, MILESTONE_KINDS, type MilestoneKind } from '../projects/milestones'

export type EventKind = 'deadline' | MilestoneKind

export const EVENT_KIND_LABEL: Record<EventKind, string> = { deadline: 'Project deadline', ...MILESTONE_KIND_LABEL }

/** A project the employee may use (assigned to it, or its manager). Used to recognise "the PAY …". */
export interface ProjectRef {
  id: string
  code: string // e.g. "PAY"
  name: string // e.g. "Payroll Revamp"
}

/** One dated event on one of the employee's own active projects. */
export interface DatedEvent {
  /** "deadline:<project id>" or "milestone:<milestone id>" — what a clarification answer carries */
  id: string
  projectId: string
  code: string
  projectName: string
  kind: EventKind
  /** the milestone's name, or "Project deadline" */
  name: string
  date: ISODate
}

const UUID = '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
const EVENT_ID_RE = new RegExp(`^(deadline|milestone):${UUID}$`, 'i')
export const isEventId = (v: unknown): v is string => typeof v === 'string' && EVENT_ID_RE.test(v)

export const deadlineEventId = (projectId: string) => `deadline:${projectId}`
export const milestoneEventId = (milestoneId: string) => `milestone:${milestoneId}`

/** Which event kinds a spoken word refers to. "release" means a release milestone, never the deadline. */
export function kindsForWord(word: string): EventKind[] {
  const w = word.toLowerCase().replace(/[- ]+/g, ' ').trim()
  switch (w) {
    case 'deadline':
    case 'due date':
      return ['deadline']
    case 'release':
      return ['release']
    case 'launch':
      return ['launch']
    case 'go live':
      return ['go_live']
    case 'delivery':
      return ['delivery']
    case 'handover':
      return ['handover']
    case 'milestone':
      return [...MILESTONE_KINDS]
    default:
      return []
  }
}

/** "PAY · Payroll Revamp — Release “Beta release”" for questions and previews. */
export function describeEvent(e: Pick<DatedEvent, 'code' | 'projectName' | 'kind' | 'name'>): string {
  const label = EVENT_KIND_LABEL[e.kind]
  return e.kind === 'deadline' ? `${e.code} · ${e.projectName} — ${label}` : `${e.code} · ${e.projectName} — ${label} “${e.name}”`
}
