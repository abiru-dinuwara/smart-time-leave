import test from 'node:test'
import assert from 'node:assert/strict'
import { cellOf, addCells, stateOf, cellSummary } from '../capacity/capacity-plan'
import { capacityViewParams, planWindow } from '../capacity/capacity'
import { budgetSummary, effortTotals, type ProjectEffortRow } from '../capacity/project-effort'
import { reportById, reportsFor, rpcArgs, reportRows } from '../reports/reports'
import { readReportParams } from '../reports/report-params'
import { navFor } from '../access/nav'

test('PM navigation includes business/project work but never employee approvals or HR administration', () => {
  const links=navFor('pm',true).flatMap(g=>g.items.map(i=>i.href))
  for(const p of ['/','/timesheet','/leave','/reports','/projects','/notifications','/profile']) assert.ok(links.includes(p))
  for(const p of ['/capacity','/approvals','/approvals/week','/team','/people','/settings','/insights','/audit']) assert.ok(!links.includes(p))
  assert.ok(!navFor('pm',false).flatMap(g=>g.items).some(i=>i.href==='/timesheet'))
})
test('budget, prior, confirmed and pending not mixed',()=>{
  assert.deepEqual(budgetSummary(100,10,20,15),{used:30,pending:15,remaining:70,ratio:.3})
  assert.equal(budgetSummary(0,0,12,0).remaining,null)
  assert.equal(budgetSummary(10,5,8,7).remaining,-3)
})
test('free and over must not cancel across employees or periods',()=>{
  const a=cellOf({scheduled:2400,leave:0,planned:2700})
  const b=cellOf({scheduled:2400,leave:0,planned:1200})
  const total=addCells(a,b)
  assert.equal(total.free,1200)
  assert.equal(total.over,300)
  assert.equal(total.remaining,900)
  assert.equal(stateOf(total),'over')
  assert.match(cellSummary(total,'Team','week'),/20 h still free/)
})
test('full leave with a plan is a conflict, never normal leave blue',()=>{
  const c=cellOf({scheduled:2400,leave:2400,planned:600,pending:0})
  assert.equal(stateOf(c),'over')
  assert.equal(c.over,600)
  assert.equal(c.allocation,null)
})
test('the visible plan and download share monthly window, span and offset',()=>{
  const q=new URLSearchParams('view=plan&unit=month&span=6&offset=2')
  const p=capacityViewParams(k=>q.get(k))
  assert.deepEqual(planWindow('2026-12-20',p.unit,p.span,p.offset),{from:'2027-02-01',to:'2027-07-31'})
  assert.deepEqual(capacityViewParams(k=>new URLSearchParams('span=3&unit=week&offset=1000').get(k)),{view:'plan',unit:'week',span:6,offset:0,weeks:4})
})
const row:ProjectEffortRow={project_id:'00000000-0000-0000-0000-000000000001',code:'PAY',project_name:'Pay',project_status:'active',pm_name:'PM',start_date:null,deadline:null,employee_id:'u1',employee_name:'Employee A',department:'IT',team_status:'Assigned',planned_minutes:1200,approved_minutes:600,pending_minutes:90,draft_minutes:30}
test('report sums are separated by status and use employee plans, not lifetime budget',()=>{
  assert.deepEqual(effortTotals([row,{...row,employee_id:'u2',planned_minutes:600,approved_minutes:0,pending_minutes:0,draft_minutes:0}]),{planned:1800,approved:600,pending:90,draft:30})
  const def=reportById('project_effort')!
  const output=reportRows(def,[{...row}])[0]
  assert.deepEqual(output.slice(-5),[20,10,1.5,.5,-10])
  assert.ok(!def.columns.some(c=>c.key==='planned_hours'))
  assert.deepEqual(reportsFor('pm').map(d=>d.id),['project_effort'])
  assert.ok(!reportsFor('employee').length)
})
test('PM report filters are identical on preview and download',()=>{
  const def=reportById('project_effort')!
  const p=readReportParams(def,new URLSearchParams('from=2026-12-01&to=2026-12-20&project='+row.project_id),'2026-12-20')
  assert.ok(!('error' in p))
  assert.deepEqual(rpcArgs(def,p),{p_from:'2026-12-01',p_to:'2026-12-20',p_project:row.project_id})
  assert.ok('error' in readReportParams(def,new URLSearchParams('project=not-a-uuid'),'2026-12-20'))
})

import { allocationBudget } from '../capacity/project-effort'
test('fixed effort budget is reconciled with allocation minutes, prior effort and over-budget plans',()=>{
 assert.deepEqual(allocationBudget(100,10,4800),{unallocated:600})
 assert.deepEqual(allocationBudget(100,10,6000),{unallocated:-600})
 assert.deepEqual(allocationBudget(0,0,60),{unallocated:null})
})

import { planReconciliation } from '../capacity/project-effort'
test('automatic budget warning keeps historical plans and actual separate, and reports only unscheduled balance',()=>{
 assert.deepEqual(planReconciliation(100,0,0,{planned:1920,future:1920}),{unscheduled:4080,over:0})
 assert.deepEqual(planReconciliation(100,10,20,{planned:4800,future:3600}),{unscheduled:600,over:0})
 assert.deepEqual(planReconciliation(100,0,110,{planned:0,future:0}),{unscheduled:0,over:600})
})
