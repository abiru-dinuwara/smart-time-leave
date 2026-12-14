// Project details form checks (update 0015). Run with:  npx tsx --test src/lib/project-form.test.ts
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { parseProjectDetails } from './project-form'

const form = (o: Record<string, string>) => {
  const base: Record<string, string> = { name: 'Website', description: '', start_date: '', deadline: '', planned_hours: '0', prior_hours: '0', ...o }
  return { get: (k: string) => (k in base ? base[k] : null) }
}
const err = (o: Record<string, string>) => {
  const r = parseProjectDetails(form(o))
  assert.equal(r.ok, false)
  return (r as { error: string }).error
}

test('valid details are trimmed and typed', () => {
  const r = parseProjectDetails(form({ name: '  Website  ', description: ' Redesign ', start_date: '2031-01-01', deadline: '2031-06-30', planned_hours: '120.5', prior_hours: '4' }))
  assert.deepEqual(r, {
    ok: true,
    value: { name: 'Website', description: 'Redesign', start_date: '2031-01-01', deadline: '2031-06-30', planned_hours: 120.5, prior_hours: 4 },
  })
})

test('empty dates become null so they can be cleared on edit', () => {
  const r = parseProjectDetails(form({}))
  assert.ok(r.ok)
  assert.equal(r.value.start_date, null)
  assert.equal(r.value.deadline, null)
})

test('name is required and limited to 120 characters', () => {
  assert.equal(err({ name: '   ' }), 'Enter a project name.')
  assert.match(err({ name: 'x'.repeat(121) }), /120 characters or fewer \(121 entered\)/)
  assert.ok(parseProjectDetails(form({ name: 'x'.repeat(120) })).ok)
})

test('description is limited to 1,000 characters', () => {
  assert.match(err({ description: 'x'.repeat(1001) }), /1,000 characters or fewer/)
})

test('dates must be real ISO dates and the deadline cannot be before the start', () => {
  assert.equal(err({ start_date: '2031-02-30' }), 'Check the dates.')
  assert.equal(err({ deadline: '30/06/2031' }), 'Check the dates.')
  assert.equal(err({ start_date: '2031-06-01', deadline: '2031-05-31' }), 'The deadline cannot be before the start date.')
  assert.ok(parseProjectDetails(form({ start_date: '2031-06-01', deadline: '2031-06-01' })).ok)
  assert.ok(parseProjectDetails(form({ deadline: '2031-06-01' })).ok)
})

test('hours: blank, negative and non-numeric are refused; 0 is allowed', () => {
  for (const bad of ['', '-1', 'abc', 'Infinity']) {
    assert.match(err({ planned_hours: bad }), /planned hours and earlier hours/)
    assert.match(err({ prior_hours: bad }), /planned hours and earlier hours/)
  }
  assert.ok(parseProjectDetails(form({ planned_hours: '0', prior_hours: '0' })).ok)
})

test('missing fields (e.g. a hand-crafted request) are refused, not defaulted', () => {
  assert.equal(parseProjectDetails({ get: () => null }).ok, false)
})
