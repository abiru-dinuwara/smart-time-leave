import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readReportParams } from './report-params'
import { reportById, rpcArgs, type ReportId } from './reports'

const today = '2026-12-20'
const project = '12345678-1234-4abc-8def-1234567890ab'
const employee = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
const parse = (id: ReportId, values: string | Record<string, string> = {}) =>
  readReportParams(reportById(id)!, new URLSearchParams(values), today)

test('missing and explicitly empty optional filters keep documented defaults', () => {
  const expected = { p_from: '2026-12-01', p_to: today, p_status: 'approved', p_department: null, p_project: null, p_employee: null }
  for (const value of [{}, { from: '', to: '', project: '', employee: '', department: '', status: '' }] as Record<string, string>[]) {
    const p = parse('timesheets', value)
    assert.ok(!('error' in p))
    assert.deepEqual(rpcArgs(reportById('timesheets')!, p), expected)
  }
  assert.deepEqual(parse('leave_balances', { year: '' }), { year: 2026 })
})

test('valid project and employee IDs, dates, departments and status are preserved in RPC args', () => {
  const p = parse('timesheets', { from: '2026-12-02', to: '2026-12-19', project, employee, department: 'Engineering', status: 'all' })
  assert.ok(!('error' in p))
  assert.deepEqual(rpcArgs(reportById('timesheets')!, p), {
    p_from: '2026-12-02', p_to: '2026-12-19', p_status: 'all', p_department: 'Engineering', p_project: project, p_employee: employee,
  })
})

test('malformed project or employee filter cannot broaden the report', () => {
  for (const key of ['project', 'employee']) {
    for (const value of ['not-a-uuid', '12345678', '  ', 'all', 'null', project + 'x']) {
      const p = parse('timesheets', { [key]: value })
      assert.ok('error' in p, key + ': ' + value)
    }
  }
})

test('valid but unknown UUID is kept: database applies the actual filter (not all records)', () => {
  const p = parse('timesheets', { project })
  assert.ok(!('error' in p))
  assert.equal(rpcArgs(reportById('timesheets')!, p).p_project, project)
})

test('other supplied malformed filters are rejected, not defaulted', () => {
  for (const values of [
    { from: '2026-02-30' }, { to: 'not-a-date' }, { from: '2026-12-21', to: today },
    { from: '2024-01-01', to: today }, { status: 'unknown' }, { department: 'x'.repeat(101) },
  ] as Record<string, string>[]) assert.ok('error' in parse('timesheets', values), JSON.stringify(values))
  assert.ok('error' in parse('leave', { leave_type: 'unknown' }))
  for (const year of ['2026garbage', '2026.0', '2e3', '2015', '2028', ' ']) {
    assert.ok('error' in parse('leave_balances', { year }), year)
  }
})

test('valid boundary filters retain existing behaviour', () => {
  for (const year of ['2016', '2026', '2027']) assert.deepEqual(parse('leave_balances', { year }), { year: Number(year) })
  const p = parse('leave', { leave_type: 'sick', department: 'x'.repeat(100), employee })
  assert.ok(!('error' in p))
  assert.equal(p.leaveType, 'sick')
  assert.equal(p.department?.length, 100)
  assert.equal(p.employee, employee)
  assert.ok(!('error' in parse('attendance', { from: '2026-12-20', to: '2026-12-20' })))
})

test('duplicate supported filters are rejected even when the first value is valid or empty', () => {
  for (const query of [
    'project=&project=not-a-uuid', 'project=' + project + '&project=' + project, 'employee=' + employee + '&employee=',
    'from=2026-12-01&from=2026-12-02', 'status=approved&status=all',
  ]) assert.ok('error' in parse('timesheets', query), query)
  assert.ok('error' in parse('leave_balances', 'year=2026&year=2027'))
})

test('filters left over from a different report are ignored as before', () => {
  assert.deepEqual(parse('leave_balances', { year: '2026', project: 'invalid' }), { year: 2026 })
})
