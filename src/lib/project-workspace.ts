/** Project sections are navigational only; route and mutation authorization is unchanged. */
export const PROJECT_TABS = ['overview', 'team', 'plan', 'milestones', 'jira', 'history', 'settings'] as const
export type ProjectTab = typeof PROJECT_TABS[number]

export function projectTab(value: string | undefined, canManage: boolean, canEditDetails: boolean): ProjectTab {
  // Unknown or disallowed tab links fall back to overview rather than exposing administrative sections.
  if (!PROJECT_TABS.includes(value as ProjectTab)) return 'overview'
  if (value === 'jira' && !canManage || value === 'settings' && !canEditDetails) return 'overview'
  return value as ProjectTab
}

export function projectTabHref(id: string, tab: ProjectTab) {
  return `/projects/${id}?tab=${tab}`
}
