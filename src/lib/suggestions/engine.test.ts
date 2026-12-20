import test from 'node:test'
import assert from 'node:assert/strict'
import type { ActivityCandidate } from '@/lib/integrations/types'
import { buildSuggestions, extractTask, matchProjects, type ProjectRef } from './engine'

const P: ProjectRef[] = [
  { id: 'p-pay', code: 'PAY', name: 'Payments Platform' },
  { id: 'p-web', code: 'WEB', name: 'Website Relaunch' },
  { id: 'p-all', code: 'ALL', name: 'Everything' },
  { id: 'p-ab', code: 'AB', name: 'Ab' },
]
const TZ = 'Asia/Colombo'
const cand = (title: string, s = '03:30', e = '05:00', id = 'e1'): ActivityCandidate => ({
  externalId: id, sourceId: 'primary', title, start: new Date(`2026-12-17T${s}:00Z`), end: new Date(`2026-12-17T${e}:00Z`), selfResponse: 'accepted', updated: null,
})
const one = (title: string, projects = P) => buildSuggestions([cand(title)], projects, TZ)[0]

test('the worked example: "PAY - Project Planning Meeting" 09:00-10:30', () => {
  const s = one('PAY - Project Planning Meeting')
  assert.equal(s.projectId, 'p-pay'); assert.deepEqual(s.candidateProjectIds, [])
  assert.equal(s.task, 'Project Planning Meeting')
  assert.deepEqual([s.workDate, s.startTime, s.endTime, s.durationMin], ['2026-12-17', '09:00', '10:30', 90])
  assert.equal(s.description, 'Meeting from Google Calendar: PAY - Project Planning Meeting')
})

test('missing-guest candidates keep the work-review notice visible in the saved suggestion description', () => {
  const item = buildSuggestions([{ ...cand('PAY - Planning'), attendanceUnverified: true }], P, TZ)[0]
  assert.match(item.description, /^Review required:/)
  assert.match(item.description, /Confirm this was work you actually did before accepting/)
  assert.equal(item.durationMin, 90)
  assert.equal(item.projectId, 'p-pay')
})

test('duration comes from the timestamps, never invented', () => {
  assert.equal(buildSuggestions([cand('x', '03:30', '03:45')], P, TZ)[0].durationMin, 15)
  assert.equal(buildSuggestions([cand('x', '03:30', '03:30')], P, TZ).length, 0) // zero length: no suggestion
  assert.equal(buildSuggestions([cand('x', '05:00', '03:30')], P, TZ).length, 0) // end before start
  assert.equal(buildSuggestions([cand('x', '17:00', '19:00')], P, TZ).length, 0)  // crosses local midnight (22:30 -> 00:30)
})

test('project matching: code anywhere (upper case), ticket keys, brackets, lead word with a separator, project name', () => {
  for (const t of ['PAY - Standup', 'Standup PAY', 'PAY-123 refinement', 'Standup (WEB)', '[pay] standup', 'pay - standup', 'Payments Platform review'])
    assert.equal(matchProjects(t, P).length >= 1, true, t)
  assert.equal(one('PAY-123 refinement').projectId, 'p-pay')
  assert.equal(one('[pay] standup').task, 'standup')
  assert.equal(one('Payments Platform review').projectId, 'p-pay')
})

test('no false positives: ordinary words that happen to equal a code or a short name', () => {
  for (const t of ['All hands meeting', 'pay day lunch', 'Weekly sync', 'Ab initio', 'Everything is fine'.replace('Everything', 'Anything')]) {
    const m = matchProjects(t, P).map((p) => p.code)
    assert.ok(!m.includes('ALL') && !m.includes('PAY') && !m.includes('AB'), `${t} -> ${m}`)
  }
  assert.equal(one('Weekly sync').projectId, null); assert.deepEqual(one('Weekly sync').candidateProjectIds, [])
  assert.equal(one('Weekly sync').task, 'Weekly sync')
})

test('several matching projects: none is chosen, the person picks from the candidates', () => {
  const s = one('PAY / WEB joint review')
  assert.equal(s.projectId, null)
  assert.deepEqual(s.candidateProjectIds, ['p-pay', 'p-web'])
  assert.equal(s.task, 'joint review')
})

test('only the projects passed in are ever offered (the caller passes the ones the person may log time on)', () => {
  assert.equal(one('WEB - Sprint review', P.filter((p) => p.code !== 'WEB')).projectId, null)
  assert.equal(one('WEB - Sprint review', []).projectId, null)
})

test('task extraction keeps the meaning and never ends up empty', () => {
  assert.equal(extractTask('PAY - Project Planning Meeting', [P[0]]), 'Project Planning Meeting')
  assert.equal(extractTask('PAY', [P[0]]), 'PAY')
  assert.equal(one('PAY').task, 'PAY')
  assert.equal(extractTask('x'.repeat(500), []).length <= 200, true)
})

test('output is deterministic and ordered by time', () => {
  const list = [cand('B', '07:00', '08:00', 'b'), cand('A', '03:30', '04:30', 'a')]
  const a = buildSuggestions(list, P, TZ), b = buildSuggestions([...list].reverse(), P, TZ)
  assert.deepEqual(a, b); assert.deepEqual(a.map((x) => x.externalId), ['a', 'b'])
})

test('a project code is not matched inside another compound code', () => {
  assert.equal(one('X-PAY - Standup').projectId, null)
  assert.equal(one('X_PAY - Standup').projectId, null)
  assert.equal(one('PAY-42 - Standup').projectId, 'p-pay')
})
