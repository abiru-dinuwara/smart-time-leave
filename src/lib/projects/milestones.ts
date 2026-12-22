// Project milestone types (update 0018). A project's DEADLINE is not a milestone: it stays
// in projects.deadline. A milestone is a separate, dated event such as a release or launch.
// The list matches the CHECK constraint on public.project_milestones.kind.

export const MILESTONE_KINDS = ['release', 'launch', 'go_live', 'delivery', 'handover', 'other'] as const
export type MilestoneKind = (typeof MILESTONE_KINDS)[number]

export const MILESTONE_KIND_LABEL: Record<MilestoneKind, string> = {
  release: 'Release',
  launch: 'Launch',
  go_live: 'Go-live',
  delivery: 'Delivery',
  handover: 'Handover',
  other: 'Other milestone',
}

export const MILESTONE_NAME_MAX = 120

export const isMilestoneKind = (v: unknown): v is MilestoneKind => typeof v === 'string' && (MILESTONE_KINDS as readonly string[]).includes(v)
