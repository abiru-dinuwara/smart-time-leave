import test from 'node:test'
import assert from 'node:assert/strict'
import { canAddSuggestion, projectChoices, sourceChangeText } from './review'

test('suggestions require an editable draft or returned day; the submitted editing window never auto-submits new work', () => {
  for (const status of [undefined, null, 'draft', 'changes']) assert.equal(canAddSuggestion(true, status), true)
  for (const status of ['submitted', 'approved', 'rejected', 'unknown']) assert.equal(canAddSuggestion(true, status), false)
  for (const status of [undefined, 'draft', 'changes', 'submitted']) assert.equal(canAddSuggestion(false, status), false)
})

test('ambiguous matches prioritize assigned projects without restricting the employee to the guessed matches', () => {
  const projects = [{ id: 'PAY' }, { id: 'OPS' }, { id: 'WEB' }]
  assert.deepEqual(projectChoices(projects, [{ id: 'WEB' }, { id: 'PAY' }, { id: 'unassigned' }]), [{ id: 'PAY' }, { id: 'WEB' }, { id: 'OPS' }])
  assert.deepEqual(projectChoices(projects, []), projects)
})

test('a source change explains the new title, day and interval without claiming to rewrite worked time', () => {
  const text = sourceChangeText('google_calendar', { kind: 'changed', title: 'PAY - Planning updated', date: '2026-12-18', start: '11:00', end: '12:30' })
  for (const expected of ['calendar meeting', 'PAY - Planning updated', '2026-12-18', '11:00–12:30', 'entry was not changed']) assert.ok(text.includes(expected))
  assert.match(sourceChangeText('jira', { kind: 'cancelled' }), /Jira item.*no longer available/)
})
