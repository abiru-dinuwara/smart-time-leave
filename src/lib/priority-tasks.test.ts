import test from 'node:test'
import assert from 'node:assert/strict'
import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import { readFileSync } from 'node:fs'
import { APP_ROLES, hasPersonalWorkflow, type AppRole } from './types'
import { navFor } from './nav'
import { ADD_TIME, REQUEST_LEAVE, REVIEW_DAY, SUGGESTIONS, approvalDestination, priorityTasks, showPersonalShortcuts, withWorkspaceView } from './priority-tasks'
import PriorityTasks from '../app/(app)/_dashboard/PriorityTasks'

const primary: Record<AppRole, string> = {
  employee: SUGGESTIONS, leader: SUGGESTIONS, pm: '/projects', manager: '/approvals',
  hr: '/settings', chro: '/insights', ceo: '/insights', admin: '/people',
}
const pathOnly = (href: string) => href.split(/[?#]/)[0]
for (const role of APP_ROLES) {
  test(`${role}: main tasks match real navigation permissions`, () => {
    const tasks = priorityTasks(role, true)
    assert.equal(tasks[0].action.href, primary[role])
    assert.ok(tasks.length >= 2 && tasks.length <= 3)
    const nav = navFor(role, true).flatMap(g => g.items.map(i => i.href))
    for (const link of tasks.flatMap(t => [t.action, ...(t.secondary ?? [])])) {
      assert.ok(nav.includes(pathOnly(link.href)), `${role}: ${link.href}`)
    }
    const html = renderToStaticMarkup(createElement(PriorityTasks, { role, tracksTime: true }))
    assert.match(html, /aria-label="Your main tasks"/)
    assert.equal(html.includes('Log time'), hasPersonalWorkflow(role))
    assert.equal(html.includes('Request leave'), hasPersonalWorkflow(role))
    const noTime = renderToStaticMarkup(createElement(PriorityTasks, { role, tracksTime: false }))
    assert.doesNotMatch(noTime, /href="\/timesheet/)
    assert.equal(showPersonalShortcuts(role), hasPersonalWorkflow(role) && role !== 'employee' && role !== 'leader')
  })
}
test('employee main actions open the correct form directly and do not require another disclosure click', () => {
  const tasks = priorityTasks('employee', true)
  assert.deepEqual(tasks.map(t=>t.action.href), [SUGGESTIONS, REQUEST_LEAVE])
  assert.equal(tasks[0].secondary?.[0].href, ADD_TIME)
  assert.equal(tasks[0].secondary?.[1].href, REVIEW_DAY)
  const ts = readFileSync('src/app/(app)/timesheet/page.tsx','utf8')
  const leave = readFileSync('src/app/(app)/leave/page.tsx','utf8')
  assert.match(ts, /id="entry-form"/)
  assert.match(ts, /open=\{manualRequested\}/)
  assert.match(ts, /editable && !manualRequested/)
  assert.match(ts, /id="submission-heading"/)
  assert.match(ts, /action=\{submitDay\}/)
  assert.match(ts, /id="suggestions" open=\{showSuggestions\}/)
  assert.match(leave, /id="leave-form"/)
  assert.match(leave, /formRequested \? \(/)
  assert.ok(ts.indexOf('entry-priority-compose') < ts.indexOf('Daily time entries'))
  assert.ok(ts.indexOf('id="suggestions"') < ts.indexOf('id="entry-form"'))
  assert.ok(ts.indexOf('id="entry-form"') < ts.indexOf('id="submission-heading"'))
  const newLeave = readFileSync('src/app/(app)/leave/NewLeave.tsx','utf8')
  assert.ok(newLeave.indexOf('<LeaveAssistant onUse') < newLeave.indexOf('<LeaveForm key='))
  assert.match(newLeave, /setManualOpen\(true\)/)
  assert.match(newLeave, /Enter leave details manually/)
  assert.equal(SUGGESTIONS, '/timesheet?suggestions=1#suggestions')
})
test('approval shortcut selects a nonempty queue and handles loading errors without inventing counts', () => {
  const counts = { leave: 0, timesheets: 3, cancellations: 0, conflicts: 0, total: 3 }
  assert.equal(approvalDestination(counts), '/approvals?tab=timesheets')
  assert.equal(approvalDestination({...counts,leave:2,total:5}), '/approvals')
  assert.equal(approvalDestination({...counts,timesheets:0,cancellations:1,total:1}), '/approvals?tab=cancellations')
  assert.equal(approvalDestination({...counts,timesheets:0,conflicts:1,total:1}), '/approvals?tab=conflicts')
  assert.equal(approvalDestination({...counts,error:true}), '/approvals')
  assert.equal(priorityTasks('manager', true, counts)[0].badge, '3 waiting')
  assert.equal(priorityTasks('manager', true, {...counts,error:true})[0].badge, undefined)
})
test('new-entry and suggestions links keep previous-day and correction routes intact', () => {
  assert.equal(withWorkspaceView('/timesheet', 'new', 'entry-form'), ADD_TIME)
  assert.equal(withWorkspaceView('/timesheet?correct=2026-12-24','new','entry-form'), '/timesheet?correct=2026-12-24&new=1#entry-form')
  assert.equal(withWorkspaceView('/timesheet?date=2026-12-23','suggestions','suggestions'), '/timesheet?date=2026-12-23&suggestions=1#suggestions')
})

test('HR and leadership navigation keep only scenario-aligned role workspaces', () => {
  const links = (role: AppRole) => navFor(role,true).flatMap(g => g.items.map(i => i.href))
  assert.deepEqual(links('hr').slice(0,4), ['/', '/settings', '/reports', '/people'])
  assert.deepEqual(links('chro').slice(0,3), ['/', '/insights', '/approvals'])
  assert.deepEqual(links('ceo').slice(0,5), ['/', '/insights', '/projects', '/reports', '/approvals'])
  assert.ok(!links('pm').includes('/capacity'))
  for (const role of ['hr','chro'] as const) for (const href of ['/team','/settings','/people','/reports','/timesheet','/leave']) assert.ok(links(role).includes(href))
  for (const href of ['/projects','/capacity','/insights','/approvals']) assert.ok(!links('hr').includes(href))
  assert.ok(!links('chro').includes('/projects'))
  assert.ok(links('chro').includes('/capacity'))
  for (const role of ['employee','leader','pm','hr','admin'] as const) assert.ok(!links(role).includes('/approvals'))
})
test('personal dashboard does not fetch or show personal work for exempt roles', async () => {
  const { default: Personal } = await import('../app/(app)/_dashboard/Personal')
  const ctx = (role: 'admin'|'ceo') => ({profile:{role},supabase:new Proxy({}, {get(){throw new Error('exempt roles must not query personal data')}})}) as unknown as Parameters<typeof Personal>[0]['ctx']
  assert.equal(await Personal({ctx:ctx('ceo')}),null)
  assert.equal(await Personal({ctx:ctx('admin')}),null)
})
