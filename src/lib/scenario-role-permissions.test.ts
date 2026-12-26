import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { renderToStaticMarkup } from 'react-dom/server'
import { navFor } from './nav'
import { priorityTasks } from './priority-tasks'
import { reportsFor } from './reports'
import { scopesFor } from './capacity'
import type { AppContext } from './auth'
import { APP_ROLES, type AppRole } from './types'
import ReportBuilder from '../app/(app)/reports/ReportBuilder'
import ProjectsView from '../app/(app)/projects/ProjectsView'
import { PROJECT_DETAIL_ROLES, PROJECT_SUMMARY_ROLES, UTILISATION_ROLES } from './permissions'

const workspaces: Record<AppRole,string[]> = {
 employee: ['/timesheet','/leave'],
 leader: ['/timesheet','/leave'],
 pm: ['/projects','/reports','/timesheet','/leave'],
 manager: ['/approvals','/team','/capacity','/reports','/timesheet','/leave'],
 hr: ['/settings','/reports','/people','/team','/approvals/history','/timesheet','/leave'],
 chro: ['/insights','/approvals','/capacity','/settings','/reports','/people','/team','/approvals/history','/timesheet','/leave'],
 ceo: ['/insights','/projects','/reports','/approvals'],
 admin: ['/people','/people/roles','/people/hierarchy','/settings','/audit','/auth/signout'],
}
const accounts=['/','/notifications','/profile']
test('all eight roles expose exactly the independent scenario role matrix, including priority links',()=>{
 for (const role of APP_ROLES){
  const routes=navFor(role,true).flatMap(g=>g.items.map(i=>i.href)).sort()
  assert.deepEqual(routes,[...accounts,...workspaces[role]].sort(),role)
  const links=priorityTasks(role,true).flatMap(t=>[t.action,...(t.secondary??[])]).map(t=>t.href.split(/[?#]/)[0])
  assert.ok(links.every(h=>routes.includes(h)),role)
 }
 assert.deepEqual(PROJECT_DETAIL_ROLES,['pm'])
 assert.deepEqual(PROJECT_SUMMARY_ROLES,['pm','ceo'])
 assert.deepEqual(UTILISATION_ROLES,['chro','ceo'])
 for(const role of APP_ROLES) assert.deepEqual(scopesFor(role),['manager','chro'].includes(role)?['team']:[],role)
})
test('HR and CHRO retain payroll, time, leave, leave balances and attendance reports but not project effort',()=>{
 for(const role of ['hr','chro'] as const) assert.deepEqual(reportsFor(role).map(r=>r.id).sort(),['attendance','leave','leave_balances','payroll','timesheets'])
 assert.deepEqual(reportsFor('pm').map(r=>r.id),['project_effort'])
 assert.deepEqual(reportsFor('ceo').map(r=>r.id),['executive_project_effort'])
})

test('unauthorised project listing rejects roles before any database request',async()=>{
 for(const role of ['employee','leader','manager','hr','chro','admin'] as const){
  const ctx={profile:{role},supabase:new Proxy({}, {get(){throw new Error('Must not access database')}})} as unknown as AppContext
  await assert.rejects(ProjectsView({ctx,sp:{}}),e=>(e as {digest?:string}).digest?.startsWith('NEXT_REDIRECT')===true)
 }
})

test('HR report URL tampering does not query PM project effort; authorised timesheet filter uses minimal RPC',async()=>{
 const calls:string[]=[]
 const query=(data:unknown)=>({
  select(){return this}, order(){return this}, eq(){return this}, limit(){return this},
  then(resolve:(v:unknown)=>void){return Promise.resolve({data,error:null}).then(resolve)},
 })
 const supabase={
  from(name:string){calls.push(name); return query([])},
  rpc(name:string){calls.push(name); return query(name==='hr_project_report_options'?[{id:'p',code:'PAY',name:'Payroll project',status:'active'}]:[])},
 }
 for(const role of ['hr','chro'] as const) {
  const ctx={profile:{role,id:'hr'},supabase,today:'2026-12-26'} as unknown as AppContext
  calls.length=0
  const blocked=renderToStaticMarkup(await ReportBuilder({ctx,reports:reportsFor(role),sp:{report:'project_effort',preview:'1'}}))
  assert.doesNotMatch(blocked,/Project effort by person|Download Excel/)
  assert.equal(calls.length,0)
  const allowed=renderToStaticMarkup(await ReportBuilder({ctx,reports:reportsFor(role),sp:{report:'timesheets'}}))
  assert.match(allowed,/PAY — Payroll project/)
  assert.ok(calls.includes('hr_project_report_options'))
  assert.ok(!calls.includes('projects'))
 }
})
test('SQL migration narrows direct RPC and RLS access without deleting business records',()=>{
 const sql=readFileSync('supabase/migrations/0034_scenario_role_permissions.sql','utf8')
 const section=(name:string)=>sql.slice(sql.toLowerCase().indexOf('function public.'+name+'(')).split(/\n(?:create(?: or replace)? function|CREATE OR REPLACE FUNCTION|drop policy)/)[0]
 assert.match(section('can_manage_project'),/public.is_role\('pm'\).*\n.*p.pm_id=auth.uid\(\)/)
 for(const name of ['project_effort_detail','project_effort_export','project_allocation_totals','jira_sites_for_mapping']) {
  assert.match(section(name),/not public.is_role\('pm'\)/,name)
  assert.doesNotMatch(section(name),/sees_all|is_role\('hr'/,name)
 }
 for (const name of ['capacity_forecast','capacity_plan','capacity_allocation_breakdown']){
  assert.match(section(name),/p_scope is distinct from 'team' or p_project is not null or not public.is_role\('manager','chro'\)/)
  assert.match(section(name),/public._assigned_approver\(p.id\) = me/)
 }
 assert.match(section('utilisation_overview'),/is_role\('chro', 'ceo'\)/)
 assert.match(section('hr_project_report_options'),/is_role\('hr','chro'\)/)
 assert.match(sql,/create policy pm_read[\s\S]*?employee_id=auth.uid\(\) or public.can_manage_project\(project_id\)/)
 assert.match(sql,/create policy project_allocations_read[\s\S]*?employee_id=auth.uid\(\) or public.can_manage_project\(project_id\)/)
 assert.doesNotMatch(sql,/\b(?:delete from|truncate table|drop table)\b/i)
})

test('0033 and 0034 can be copied into the SQL Editor without SELECT INTO or temporary-table detection',()=>{
 for (const file of ['0033_pm_project_week_availability.sql','0034_scenario_role_permissions.sql']){
  const sql=readFileSync('supabase/migrations/'+file,'utf8').replace(/^\s*--.*$/gm,'')
  assert.doesNotMatch(sql,/\binto\b/i,file)
  assert.doesNotMatch(sql,/\bcreate\s+(?:temp(?:orary)?\s+)?table\b/i,file)
  assert.match(sql,/^\s*begin;/i,file)
  assert.match(sql,/commit;\s*$/i,file)
  const delimiters=sql.match(/\$[A-Za-z_]*\$/g)??[]
  const counts=new Map<string,number>()
  for (const delim of delimiters) counts.set(delim,(counts.get(delim)??0)+1)
  for (const [delim,count] of counts) assert.equal(count%2,0,`${file}: ${delim}`)
 }
})

test('dashboard verification is one read-only metadata query, with no table creation or procedural blocks',()=>{
 const sql=readFileSync('supabase/tests/verify_0034_scenario_role_permissions.sql','utf8').replace(/^\s*--.*$/gm,'')
 assert.match(sql,/^\s*with expected_functions\(/)
 assert.doesNotMatch(sql,/\b(?:do|begin|commit|rollback|create|alter|drop|insert|update|delete|truncate|into)\b/i)
 assert.doesNotMatch(sql,/\$[A-Za-z_]*\$/)
 assert.equal((sql.match(/;/g)??[]).length,1)
 assert.match(sql,/has_function_privilege\('authenticated'/)
 assert.match(sql,/has_function_privilege\('anon'/)
 assert.match(sql,/pg_catalog\.pg_policies/)
 assert.match(sql,/c\.relrowsecurity/)
 assert.match(sql,/then 'PASS' else 'FAIL'/)
})
