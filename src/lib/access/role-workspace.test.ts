import test from 'node:test'
import assert from 'node:assert/strict'
import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import { navFor } from './nav'
import { APP_ROLES, hasPersonalWorkflow, ROLE_LABEL } from '../shared/types'
import { CAPACITY_SCOPES, PROJECT_DETAIL_ROLES, REPORT_WORKSPACE_ROLES, TEAM_OVERVIEW_ROLES, UTILISATION_ROLES } from './permissions'
import { reportsFor, reportById, reportRows } from '../reports/reports'
import { scopesFor } from '../capacity/capacity'
import { availabilityState } from '../capacity/team-availability'
import { ApprovalNav } from '../../app/(app)/approvals/ApprovalNav'
import { signedEffort } from '../capacity/project-effort'

for (const role of APP_ROLES) test(`${role}: task-first sidebar, role scope and no duplicate paths`,()=>{
 const links=navFor(role,true).flatMap(g=>g.items.map(i=>i.href))
 assert.equal(links.length,new Set(links).size)
 assert.equal(links.includes('/timesheet'),hasPersonalWorkflow(role))
 assert.equal(links.includes('/leave'),hasPersonalWorkflow(role))
 assert.equal(links.includes('/capacity'),CAPACITY_SCOPES[role].length>0)
 assert.equal(links.includes('/team'),TEAM_OVERVIEW_ROLES.includes(role))
 assert.equal(links.includes('/insights'),UTILISATION_ROLES.includes(role))
 assert.equal(links.includes('/reports'),REPORT_WORKSPACE_ROLES.includes(role))
 assert.equal(links.includes('/approvals'),['manager','chro','ceo'].includes(role))
 assert.equal(links.includes('/projects'),PROJECT_DETAIL_ROLES.includes(role)||role==='ceo')
 assert.equal(links.includes('/audit'),role==='admin')
 assert.deepEqual(scopesFor(role),CAPACITY_SCOPES[role])
 assert.ok(!navFor(role,false).flatMap(g=>g.items).some(i=>i.href==='/timesheet'))
})
test('approval navigation keeps requests, weekly review and history in one workspace',()=>{
 const html=renderToStaticMarkup(createElement(ApprovalNav,{current:'week'}))
 for(const path of ['/approvals','/approvals/week','/approvals/history'])assert.ok(html.includes(path))
 assert.match(html,/Weekly review/)
})
test('CEO aggregate report has no employee fields and reports accurate signed variance',()=>{
 assert.deepEqual(reportsFor('ceo').map(r=>r.id),['executive_project_effort'])
 const def=reportById('executive_project_effort')!
 assert.ok(!def.columns.some(c=>/employee|department|pm_name|task/.test(c.key)))
 assert.deepEqual(reportRows(def,[{planned_minutes:480,approved_minutes:300,pending_minutes:90,draft_minutes:60}])[0].slice(-5),[8,5,1.5,1,-3])
 assert.equal(signedEffort(-180,String),'−180')
 assert.equal(signedEffort(180,String),'+180')
 assert.equal(signedEffort(0,String),'0')
 assert.deepEqual(reportsFor('pm').map(r=>r.id),['project_effort'])
 assert.equal(reportsFor('admin').length,0)
 assert.ok(reportsFor('hr').some(r=>r.id==='payroll'))
})
test('non-working and holiday people are never counted as available; partial is not fully absent',()=>{
 const base={working_minutes:480,available_minutes:480,full_leave:false,am_leave:false,pm_leave:false,holiday:false,non_working:false}
 assert.equal(availabilityState(undefined),'unknown')
 assert.equal(availabilityState(base),'available')
 assert.equal(availabilityState({...base,holiday:true,working_minutes:0,available_minutes:0}),'nonworking')
 assert.equal(availabilityState({...base,non_working:true,working_minutes:0,available_minutes:0}),'nonworking')
 assert.equal(availabilityState({...base,am_leave:true,available_minutes:240}),'partial')
 assert.equal(availabilityState({...base,full_leave:true,available_minutes:0}),'away')
})
if(process.env.STLA_ROLE_PREVIEW_DIR) test('render the actual navigation shell for each role',async()=>{
 const fs=await import('node:fs/promises')
 const path=await import('node:path')
 const {default: AppShell}=await import('../../components/AppShell')
 const {PageHead}=await import('../../components/ui')
 const {PathnameContext}=await import('next/dist/shared/lib/hooks-client-context.shared-runtime')
 const dest=process.env.STLA_ROLE_PREVIEW_DIR!
 await fs.mkdir(dest,{recursive:true})
 const css=await fs.readFile('src/app/globals.css','utf8')
 for(const role of APP_ROLES){
   const html=renderToStaticMarkup(createElement(PathnameContext.Provider,{value:'/'},
     createElement(AppShell,{nav:navFor(role,true),counts:{approvals:['manager','chro','ceo'].includes(role)?2:0,notifications:1},orgName:'Demo company',userName:'QA '+ROLE_LABEL[role],userEmail:'qa@example.test',roleLabel:ROLE_LABEL[role],children:createElement(PageHead,{title:ROLE_LABEL[role]+' workspace',sub:'Local navigation fixture'})})))
   await fs.writeFile(path.join(dest,role+'.html'),`<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><style>${css}</style></head><body>${html}</body></html>`)
 }
})
