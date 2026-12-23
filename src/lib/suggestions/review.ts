// Review policy shared by the timesheet page and its server action.
export function canAddSuggestion(editable: boolean, sheetStatus?: string | null): boolean {
  return editable && (!sheetStatus || sheetStatus === 'draft' || sheetStatus === 'changes')
}

/** Matches come first, but the employee can always choose any assigned project. */
export function projectChoices<T extends { id: string }>(projects: T[], candidates: { id: string }[]): T[] {
  const ids = new Set(candidates.map((p) => p.id))
  return [...projects.filter((p) => ids.has(p.id)), ...projects.filter((p) => !ids.has(p.id))]
}

export function sourceChangeText(provider: string, change: { kind?: string; title?: string; date?: string; start?: string; end?: string }): string {
  const source = provider === 'jira' ? 'Jira item' : 'calendar meeting'
  if (change.kind === 'cancelled') return `This ${source} is no longer available for this day (removed, declined, moved${provider === 'jira' ? '' : ' or excluded by the current import filters'}). Your timesheet entry was not changed.`
  // A source edit is shown for review; it never automatically rewrites the accepted timesheet entry.
  const details = [change.title, change.date, change.start && change.end ? `${change.start}–${change.end}` : null].filter(Boolean).join(' · ')
  return `This ${source} changed${details ? `: ${details}` : ''}. Your timesheet entry was not changed; review your entry and correct it if needed.`
}
