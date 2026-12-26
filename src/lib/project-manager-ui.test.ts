import test from 'node:test'
import assert from 'node:assert/strict'
import {createElement, Fragment} from 'react'
import {renderToStaticMarkup} from 'react-dom/server'
import PlanMatrix from '../app/(app)/capacity/PlanMatrix'
import PmSection from '../app/(app)/_dashboard/PmSection'
import ReportBuilder from '../app/(app)/reports/ReportBuilder'
import {reportsFor} from './reports'
import type {PlanRow} from './capacity-plan'
import type {ProjectEffortRow} from './project-effort'
import type {AppContext} from './auth'

const id='00000000-0000-0000-0000-000000000001'
const plan=(o:Partial<PlanRow>={}):PlanRow=>({
 user_id:'a',full_name:'Alice QA',department:'Delivery',role:'employee',emp_no:'A1',bucket_start:'2026-12-21',
 scheduled_minutes:2400,leave_minutes:0,pending_minutes:0,available_minutes:2400,allocated_minutes:2700,working_days:5,leave_days:0,...o
})
test('rendered allocation matrix shows assigned names, other commitments, pending risk and separate free/over',()=>{
 const html=renderToStaticMarkup(createElement(PlanMatrix,{unit:'week',rows:[plan(),plan({user_id:'b',full_name:'Bob QA',allocated_minutes:1200,pending_minutes:1500})],breakdown:[{user_id:'a',project_id:id,code:'PAY',project_name:'Payroll',allocated_minutes:1500},{user_id:'a',project_id:null,code:'OTHER',project_name:'Other project commitments',allocated_minutes:1200}],error:null,projectId:id}))
 for(const value of ['Alice QA','Bob QA','PAY 25 h','Other projects 20 h','45 h planned','5 h over','20 h free','Pending leave could reduce available capacity','All project commitments']) assert.ok(html.includes(value),value)
 assert.match(html,/cap-red/)
})
test('capacity data error renders error rather than a fake empty plan',()=>{
 const html=renderToStaticMarkup(createElement(PlanMatrix,{unit:'week',rows:[],breakdown:[],error:'Unable to load plans'}))
 assert.match(html,/Unable to load plans/)
 assert.doesNotMatch(html,/Nobody to plan yet/)
})
const fixture:ProjectEffortRow={project_id:id,code:'PAY',project_name:'Payroll',project_status:'active',pm_name:'QA PM',start_date:'2026-12-01',deadline:'2027-01-31',employee_id:'a',employee_name:'Alice QA',department:'Delivery',team_status:'Assigned',planned_minutes:1500,approved_minutes:600,pending_minutes:90,draft_minutes:30}
const bob={...fixture,employee_id:'b',employee_name:'Bob QA',planned_minutes:540,approved_minutes:0,pending_minutes:0,draft_minutes:0}
function context(){
 const project={id,code:'PAY',name:'Payroll',status:'active',planned_hours:100,prior_hours:10,deadline:'2027-01-31'}
 const calls:{name:string;args:unknown}[]=[]
 const query=(data:unknown)=>({
  select(){return this},eq(k:string,v:unknown){calls.push({name:k,args:v});return this},order(){return this},limit(){return this},in(){return this},
  range(){return Promise.resolve({data,error:null})},
  then(resolve:(v:unknown)=>void){return Promise.resolve({data,error:null}).then(resolve)}
 })
 const supabase={from(name:string){return query(name==='projects'?[project]:[])},rpc(name:string,args:unknown){
   calls.push({name,args});return query(name==='project_hours'?[{project_id:id,approved_hours:20,pending_hours:1.5}]:name==='project_effort_detail'?[fixture,bob]:[])
 }}
 return {calls,ctx:{supabase,profile:{id:'pm',role:'pm'},today:'2026-12-20',org:{timezone:'Asia/Colombo'}} as unknown as AppContext}
}
test('PM dashboard renders zero-logged assignee and separates weekly planned / actual / draft',async()=>{
 const {ctx}=context()
 const html=renderToStaticMarkup(await PmSection({ctx}))
 for(const value of ['Alice QA','Bob QA','Planned this week','34h','Approved','Pending','Draft / changes','70h budget left','Confirmed effort']) assert.ok(html.includes(value),value)
})
test('PM report preview exposes eligible rows, project filter and matching CSV and Excel links',async()=>{
 const {ctx,calls}=context()
 const html=renderToStaticMarkup(await ReportBuilder({ctx,reports:reportsFor('pm'),sp:{report:'project_effort',from:'2026-12-14',to:'2026-12-20',project:id,preview:'1'}}))
 for(const value of ['Alice QA','Bob QA','Planned in range (h)','Current assignment','Download CSV','Download Excel','project='+id,'25','9'])assert.ok(html.includes(value),value)
 assert.ok(calls.some(c=>c.name==='pm_id'&&c.args==='pm'))
 assert.deepEqual(calls.find(c=>c.name==='project_effort_detail')?.args,{p_from:'2026-12-14',p_to:'2026-12-20',p_project:id})
})

import ProjectsView from '../app/(app)/projects/ProjectsView'
import CapacityView from '../app/(app)/capacity/CapacityView'
import ProjectDetail from '../app/(app)/projects/[id]/ProjectDetail'
import { ProjectOverview } from '../components/ProjectOverview'
import { projectTab, projectTabHref } from './project-workspace'
import { navFor } from './nav'

const pmId='00000000-0000-0000-0000-000000000011'
const personId='00000000-0000-0000-0000-000000000012'
const candidateId='00000000-0000-0000-0000-000000000013'
const sampleProject={id,code:'PAY',name:'Payroll portal',description:'Payroll project description',pm_id:pmId,status:'active',planned_hours:100,prior_hours:10,start_date:'2026-12-01',deadline:'2027-01-31'}
function detailContext(role='pm',status='active') {
 const calls:{name:string;args:unknown}[]=[]
 const members=[{id:'m1',employee_id:personId,assigned_at:'2026-12-01T00:00:00Z',unassigned_at:null,active:true,employee:{full_name:'Alice QA',department:'Delivery',role:'employee',position:'Developer',active:true,tracks_time:true},assigner:{full_name:'QA PM'},unassigner:null}]
 const tableData:Record<string,unknown>={projects:{...sampleProject,status},project_members:members,profiles:{full_name:'QA PM',active:true,tracks_time:true},project_allocations:[{id:'plan1',employee_id:personId,from_date:'2026-12-14',to_date:'2027-01-08',hours_per_week:25,note:'Payroll implementation',ended_on:null}],project_milestones:[{id:'ms1',name:'Release 2.0',kind:'release',milestone_date:'2027-01-20'}],jira_project_mappings:[{id:'jira1',site_id:'site1',site_name:'QA Jira',jira_project_key:'PAY'}]}
 const rpcData:Record<string,unknown>={project_next_week_availability:[{employee_id:personId,employee_name:'Alice QA',available_minutes:1800,planned_minutes:1200,free_minutes:600,overbooked_minutes:0,pending_risk_minutes:0}],project_allocation_totals:[{project_id:id,allocation_id:'plan1',employee_id:personId,planned_minutes:4800,future_minutes:3300,scheduled_minutes:5760,available_minutes:null,working_days:12,from_date:'2026-12-14',to_date:'2027-01-08'}],project_hours:[{project_id:id,approved_hours:20,pending_hours:1.5}],project_effort_detail:[{...fixture,employee_id:personId}],project_candidate_departments:[{department:'Delivery'}],project_assignment_candidates:[{id:candidateId,full_name:'Charlie QA',email:'charlie@example.test',department:'Delivery',role:'employee',position:'Developer'}],jira_sites_for_mapping:[{site_id:'site1',site_name:'QA Jira'}]}
 const query=(data:unknown,table?:string)=>({
  select(s:string){if(table==='profiles'&&s==='department') return query([{department:'Delivery'}]);return this},
  eq(){return this},in(){return this},order(){return this},not(){return this},limit(){return this},
  range(){return Promise.resolve({data,error:null})},maybeSingle(){return Promise.resolve({data,error:null})},
  then(resolve:(v:unknown)=>void){return Promise.resolve({data,error:null}).then(resolve)}
 })
 const supabase={from(name:string){return query(tableData[name]??[],name)},rpc(name:string,args:unknown){calls.push({name,args});return query(rpcData[name]??[])}}
 return {calls,ctx:{supabase,profile:{id:pmId,role},today:'2026-12-20',org:{timezone:'Asia/Colombo'}} as unknown as AppContext}
}

test('project workspace sections are real navigable links; permissions hide management tabs',()=>{
 assert.equal(projectTab('invalid',true,true),'overview')
 assert.equal(projectTab('jira',false,false),'overview')
 assert.equal(projectTab('settings',true,false),'overview')
 assert.equal(projectTab('plan',false,false),'plan')
 assert.equal(projectTabHref(id,'team'),`/projects/${id}?tab=team`)
 assert.deepEqual(navFor('pm',true)[0].items.map(i=>i.href),['/','/projects','/reports'])
})
test('PM project overview provides accurate summary, employee weekly plan and statuses and direct planning links',async()=>{
 const {ctx}=detailContext()
 const html=renderToStaticMarkup(await ProjectDetail({ctx,id,sp:{}}))
 for(const label of ['Payroll portal','Assigned employees','Planned this week','25h','70h budget left','Alice QA','Weekly effort by person','Draft / changes','tab=team','tab=plan','tab=milestones','tab=jira','tab=history','tab=settings']) assert.ok(html.includes(label),label)
 assert.doesNotMatch(html,/id="as-q"|id="al-emp"|id="jm-site"/)
})
test('PM team tab keeps assignment search and omits duplicate time columns',async()=>{
 const {ctx}=detailContext()
 const html=renderToStaticMarkup(await ProjectDetail({ctx,id,sp:{tab:'team',q:'Charlie'}}))
 for(const label of ['Alice QA','Charlie QA','Find employees','Assign employees','Unassign','name="tab" value="team"','tab=team&amp;q=Charlie']) assert.ok(html.includes(label),label)
 assert.doesNotMatch(html,/id="al-emp"|id="jm-site"|Planned this week|Logged this week/)
})
test('PM planning tab shows assigned people and owner, existing plans, hours and save/end options',async()=>{
 const {ctx}=detailContext()
 const html=renderToStaticMarkup(await ProjectDetail({ctx,id,sp:{tab:'plan'}}))
 for(const label of ['Alice QA','QA PM (Project manager)','Plan employee hours','Next-week availability','Available for project','30h','10h free','Hours a week','Payroll implementation','25','Save weekly limit','Refresh plan','Current plan','value="40"']) assert.ok(html.includes(label),label)
 assert.doesNotMatch(html,/id="as-q"|id="jm-site"/)
})
test('PM milestones, Jira, assignment history and settings render their own controls',async()=>{
 const {ctx}=detailContext()
 const sections:Record<string,string[]>={milestones:['Release 2.0','Edit milestone','Add milestone'],jira:['QA Jira','Jira project key','Map Jira project'],history:['Assignment history','Alice QA','QA PM'],settings:['Edit project details','Save project details','Archive']}
 for(const [tab,labels] of Object.entries(sections)){
  const html=renderToStaticMarkup(await ProjectDetail({ctx,id,sp:{tab}}))
  for(const label of labels) assert.ok(html.includes(label),tab+': '+label)
  assert.doesNotMatch(html,/id="as-q"|id="al-emp"/)
 }
})
test('archived projects cannot add new plan or assignments but history and reactivation are present',async()=>{
 const {ctx}=detailContext('pm','archived')
 const planHtml=renderToStaticMarkup(await ProjectDetail({ctx,id,sp:{tab:'plan'}}))
 assert.doesNotMatch(planHtml,/id="al-emp"|Save weekly limit|Refresh plan/)
 assert.match(planHtml,/Payroll implementation/)
 const teamHtml=renderToStaticMarkup(await ProjectDetail({ctx,id,sp:{tab:'team'}}))
 assert.match(teamHtml,/Reactivate the project to assign people/)
 assert.doesNotMatch(teamHtml,/id="as-q"/)
 const settingsHtml=renderToStaticMarkup(await ProjectDetail({ctx,id,sp:{tab:'settings'}}))
 assert.match(settingsHtml,/Reactivate/)
 assert.doesNotMatch(settingsHtml,/Save project details/)
})
test('CEO cannot open personal project plans; HR can manage team and plans but cannot edit owner-only settings',async()=>{
 const ceo=detailContext('ceo')
 await assert.rejects(ProjectDetail({ctx:ceo.ctx,id,sp:{tab:'plan'}}))
 const hr=detailContext('hr')
 const hrHtml=renderToStaticMarkup(await ProjectDetail({ctx:hr.ctx,id,sp:{tab:'plan'}}))
 assert.match(hrHtml,/Save weekly limit/)
 assert.doesNotMatch(hrHtml,/tab=settings/)
})
test('project card roster shows named zero-time workers and missing data stays unavailable',()=>{
 const html=renderToStaticMarkup(createElement(ProjectOverview,{project:sampleProject,today:'2026-12-20',teamCount:2,confirmed:{approved_hours:20,pending_hours:1.5},rows:[fixture,bob],showTeam:true}))
 for(const label of ['Alice QA','Bob QA','Assigned employees','Planned this week','34h','70h budget left','All people &amp; weekly effort','Manage team','Plan hours'])assert.ok(html.includes(label),label)
 const failed=renderToStaticMarkup(createElement(ProjectOverview,{project:sampleProject,today:'2026-12-20',teamCount:null,confirmed:null,rows:[],showTeam:true,effortError:'Unavailable'}))
 assert.match(failed,/Team information unavailable/)
 assert.match(failed,/Confirmed hours unavailable/)
 assert.doesNotMatch(failed,/0h budget left|No eligible assigned employees/)
})
test('capacity cell exposes all booked and leave hours when fully on leave and over capacity',()=>{
 const html=renderToStaticMarkup(createElement(PlanMatrix,{unit:'week',rows:[plan({leave_minutes:2400,available_minutes:0,allocated_minutes:600,pending_minutes:60})],breakdown:[],error:null,projectId:id}))
 for(const label of ['10 h over','0 h available','10 h planned','40 h approved leave','1 h pending leave'])assert.ok(html.includes(label),label)
})
test('project report totals use selected range and no unauthorized People link is shown',async()=>{
 const {ctx}=context()
 const html=renderToStaticMarkup(await ReportBuilder({ctx,reports:reportsFor('pm'),sp:{report:'project_effort',from:'2026-12-14',to:'2026-12-20',project:id,preview:'1'}}))
 for(const label of ['Planned in range','34h','Approved in range','10h','Awaiting approval','1h 30m','Download Excel'])assert.ok(html.includes(label),label)
 assert.doesNotMatch(html,/href="\/people"/)
})

function listContext(role='pm'){
 const calls:{name:string;args:unknown}[]=[]
 const project={...sampleProject}
 const flex={...project,id:'00000000-0000-0000-0000-000000000021',code:'WEB',name:'Website delivery',description:'Website refresh',planned_hours:200,prior_hours:0}
 const old={...project,id:'00000000-0000-0000-0000-000000000022',code:'OLD',name:'Archived example',status:'archived'}
 const all=[project,flex,old]
 const query=(data:unknown)=>({
  select(){return this},eq(k:string,v:unknown){calls.push({name:k,args:v});return Array.isArray(data)?query(data.filter(row=>row[k]===v)):this},
  order(){return this},in(){return this},limit(){return this},range(){return Promise.resolve({data,error:null})},
  then(resolve:(v:unknown)=>void){return Promise.resolve({data,error:null}).then(resolve)}
 })
 const supabase={from(name:string){return query(name==='projects'?all:[])},rpc(name:string,args:unknown){calls.push({name,args});return query(
 name==='executive_project_catalog'?all:name==='executive_project_effort'?[{project_id:id,code:'PAY',project_name:'Payroll portal',project_status:'active',planned_minutes:2040,approved_minutes:600,pending_minutes:90,draft_minutes:30,budget_hours:100,prior_hours:10}]:name==='project_hours'?[{project_id:id,approved_hours:20,pending_hours:1.5},{project_id:flex.id,approved_hours:40,pending_hours:5}]:
 name==='project_allocation_totals'?[{project_id:id,allocation_id:'plan1',employee_id:'a',planned_minutes:4800,future_minutes:3300,scheduled_minutes:5760,available_minutes:5280,working_days:12,from_date:'2026-12-14',to_date:'2027-01-08'}]:name==='project_team_counts'?[{project_id:id,eligible_assigned:2},{project_id:flex.id,eligible_assigned:1}]:
 name==='project_effort_detail'?[fixture,bob,{...fixture,project_id:flex.id,code:'WEB',project_name:flex.name,employee_name:'Charlie QA',planned_minutes:1200,approved_minutes:360}]:
 name==='capacity_plan'?[plan(),plan({user_id:'b',full_name:'Bob QA',allocated_minutes:1200,pending_minutes:1500})]:
 name==='capacity_allocation_breakdown'?[{user_id:'a',project_id:id,code:'PAY',project_name:'Payroll',allocated_minutes:1500},{user_id:'a',project_id:null,code:'OTHER',project_name:'Other commitments',allocated_minutes:1200},{user_id:'b',project_id:id,code:'PAY',project_name:'Payroll',allocated_minutes:1200}]:
 name==='capacity_forecast'?[{user_id:'a',full_name:'Alice QA',department:'Delivery',role:'employee',week_start:'2026-12-21',working_minutes:2400,available_minutes:1800,leave_minutes:600,pending_minutes:0}]:[]) }}
 return {calls,ctx:{supabase,profile:{id:pmId,role},today:'2026-12-20',org:{timezone:'Asia/Colombo'}} as unknown as AppContext}
}
test('project list filters active/archive and searches projects, retaining roster and weekly hours',async()=>{
 const {ctx,calls}=listContext()
 const html=renderToStaticMarkup(await ProjectsView({ctx,sp:{}}))
 for(const label of ['Payroll portal','Website delivery','Alice QA','Bob QA','25h','9h','Find a project','New project','tab=plan']) assert.ok(html.includes(label),label)
 assert.doesNotMatch(html,/Archived example|id="np-code"/)
 const create=renderToStaticMarkup(await ProjectsView({ctx,sp:{new:'1'}}))
 assert.match(create,/id="np-code"/)
 assert.match(create,/Create project/)
 assert.ok(calls.some(c=>c.name==='pm_id'&&c.args===pmId))
 const searched=renderToStaticMarkup(await ProjectsView({ctx,sp:{q:'website'}}))
 assert.match(searched,/Website delivery/)
 assert.doesNotMatch(searched,/Payroll portal/)
 const archived=renderToStaticMarkup(await ProjectsView({ctx,sp:{view:'archived'}}))
 assert.match(archived,/Archived example/)
 assert.doesNotMatch(archived,/Payroll portal/)
})
test('capacity view shows project selector and validated monthly navigation and matching export',async()=>{
 const {ctx,calls}=listContext('hr')
 const html=renderToStaticMarkup(await CapacityView({ctx,sp:{scope:'project',project:id,unit:'month',span:'3',offset:'1'}}))
 for(const label of ['Workload plan','Leave forecast','Weekly','Monthly','Plan hours','Download CSV','unit=month','span=3','offset=1','Alice QA','Bob QA'])assert.ok(html.includes(label),label)
 assert.doesNotMatch(html,/Week by week/)
 assert.deepEqual(calls.find(c=>c.name==='capacity_plan')?.args,{p_from:'2027-01-01',p_to:'2027-03-31',p_project:id,p_scope:'project',p_unit:'month'})
 const summary=renderToStaticMarkup(await CapacityView({ctx,sp:{scope:'project',project:id,view:'summary'}}))
 assert.match(summary,/Week by week/)
 assert.doesNotMatch(summary,/Resource allocation matrix/)
 const invalid=renderToStaticMarkup(await CapacityView({ctx,sp:{scope:'project',project:'not-available'}}))
 assert.match(invalid,/That project is not available/)
 assert.doesNotMatch(invalid,/Download CSV/)
})


test('CEO project list and executive report contain only aggregate project information',async()=>{
 const {ctx,calls}=listContext('ceo')
 const html=renderToStaticMarkup(await ProjectsView({ctx,sp:{}}))
 assert.match(html,/Project summaries/)
 assert.match(html,/Payroll portal/)
 assert.match(html,/executive_project_effort/)
 assert.doesNotMatch(html,/Alice QA|Bob QA|Project manager|Manage team|tab=team|tab=plan|Payroll project description/)
 assert.ok(calls.some(c=>c.name==='executive_project_catalog'))
 const report=renderToStaticMarkup(await ReportBuilder({ctx,reports:reportsFor('ceo'),sp:{report:'executive_project_effort',from:'2026-12-14',to:'2026-12-20',project:id,preview:'1'}}))
 assert.match(report,/Executive project effort/)
 assert.match(report,/Approved minus plan/)
 assert.match(report,/Download CSV/)
 assert.doesNotMatch(report,/Employee<|Alice QA|Bob QA|Project manager/)
})
test('PM and CEO capacity page rejects direct access before any query',async()=>{
 for(const role of ['pm','ceo']){
  const {ctx,calls}=listContext(role)
  await assert.rejects(CapacityView({ctx,sp:{scope:'project',project:id}}))
  assert.equal(calls.length,0)
 }
})

// Optional visual fixtures: synthetic records rendered through the actual components.
// STLA_UI_PREVIEW_DIR=/absolute/path node --import tsx --test src/lib/project-manager-ui.test.ts
if (process.env.STLA_UI_PREVIEW_DIR) test('generate visual fixtures for local browser layout checks',async()=>{
 const fs=await import('node:fs/promises')
 const path=await import('node:path')
 const {default:AppShell}=await import('../components/AppShell')
 const {PageHead}=await import('../components/ui')
 const {PathnameContext}=await import('next/dist/shared/lib/hooks-client-context.shared-runtime')
 const dest=process.env.STLA_UI_PREVIEW_DIR!
 await fs.mkdir(dest,{recursive:true})
 const css=await fs.readFile('src/app/globals.css','utf8')
 const {ctx}=detailContext()
 const header=(title:string,sub:string)=>createElement(PageHead,{title,sub})
 const shellFor=(role: 'pm'|'hr'|'ceo',pathname:string,...children:React.ReactNode[])=>createElement(PathnameContext.Provider,{value:pathname},createElement(AppShell,{nav:navFor(role,true),counts:{approvals:0,notifications:2},orgName:'Demo company',userName:'QA '+role.toUpperCase(),userEmail:'qa@example.test',roleLabel:role==='pm'?'Project Manager':role.toUpperCase(),children:createElement(Fragment,null,...children)}))
 const shell=(pathname:string,...children:React.ReactNode[])=>shellFor('pm',pathname,...children)
 const pages:Record<string,React.ReactNode>={
  dashboard:shell('/',createElement(PageHead,{title:'Good morning, QA',sub:'Sunday, 20 December 2026 · Project Manager',className:'dashboard-head',children:createElement(Fragment,null,createElement('a',{href:'/reports',className:'btn'},'Effort report'),createElement('a',{href:'/projects?new=1',className:'btn primary'},'New project'))}),await PmSection({ctx:context().ctx})),
  projects:shell('/projects',await ProjectsView({ctx:listContext().ctx,sp:{}})),
  capacityView:shellFor('hr','/capacity',await CapacityView({ctx:listContext('hr').ctx,sp:{scope:'project',project:id}})),
  leaveForecast:shellFor('hr','/capacity',await CapacityView({ctx:listContext('hr').ctx,sp:{scope:'project',project:id,view:'summary'}})),
  overview:shell('/projects/'+id,await ProjectDetail({ctx,id,sp:{}})),
  team:shell('/projects/'+id,await ProjectDetail({ctx,id,sp:{tab:'team'}})),
  plan:shell('/projects/'+id,await ProjectDetail({ctx,id,sp:{tab:'plan'}})),
  milestones:shell('/projects/'+id,await ProjectDetail({ctx,id,sp:{tab:'milestones'}})),
  jira:shell('/projects/'+id,await ProjectDetail({ctx,id,sp:{tab:'jira'}})),
  history:shell('/projects/'+id,await ProjectDetail({ctx,id,sp:{tab:'history'}})),
  settings:shell('/projects/'+id,await ProjectDetail({ctx,id,sp:{tab:'settings'}})),
  capacity:shellFor('hr','/capacity',header('Capacity planning','Payroll portal · Weekly workload'),createElement(PlanMatrix,{unit:'week',rows:[plan(),plan({user_id:'b',full_name:'Bob QA',allocated_minutes:1200,pending_minutes:1500}),plan({bucket_start:'2026-12-28',allocated_minutes:1200}),plan({user_id:'b',full_name:'Bob QA',bucket_start:'2026-12-28',allocated_minutes:0})],breakdown:[{user_id:'a',project_id:id,code:'PAY',project_name:'Payroll',allocated_minutes:2700},{user_id:'a',project_id:null,code:'OTHER',project_name:'Other project commitments',allocated_minutes:1200},{user_id:'b',project_id:id,code:'PAY',project_name:'Payroll',allocated_minutes:1200}],error:null,projectId:id})),
  executiveProjects:shellFor('ceo','/projects',await ProjectsView({ctx:listContext('ceo').ctx,sp:{}})),
  executiveReport:shellFor('ceo','/reports',await ReportBuilder({ctx:listContext('ceo').ctx,reports:reportsFor('ceo'),sp:{report:'executive_project_effort',from:'2026-12-14',to:'2026-12-20',project:id,preview:'1'}})),
  report:shell('/reports',header('Reports & Exports','Review project hours, then download your report.'),await ReportBuilder({ctx:context().ctx,reports:reportsFor('pm'),sp:{report:'project_effort',from:'2026-12-14',to:'2026-12-20',project:id,preview:'1'}}))
 }
 for(const [name,body] of Object.entries(pages)){
  const markup=renderToStaticMarkup(body)
  const html=`<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><style>${css}</style><title>Local fixture — ${name}</title></head><body>${markup}<script>window.addEventListener('load',()=>{document.body.dataset.viewport=innerWidth; document.body.dataset.pagewidth=document.documentElement.scrollWidth; document.body.dataset.mainwidth=document.querySelector('main').clientWidth;});</script></body></html>`
  await fs.writeFile(path.join(dest,name+'.html'),html)
 }
})

test('allocation total and fixed budget reconcile across overview, plan and capacity',async()=>{
 const {ctx,calls}=detailContext()
 const overview=renderToStaticMarkup(await ProjectDetail({ctx,id,sp:{week:'2027-01-04'}}))
 for(const label of ['Fixed effort budget','Remaining actual budget','100h','25h','2027-01-11']) assert.ok(overview.includes(label),label)
 assert.deepEqual(calls.find(c=>c.name==='project_effort_detail')?.args,{p_from:'2027-01-04',p_to:'2027-01-10',p_project:id})
 const planHtml=renderToStaticMarkup(await ProjectDetail({ctx,id,sp:{tab:'plan'}}))
 for(const label of ['Fixed effort budget','Remaining actual budget','70h','View week','Hours / week']) assert.ok(planHtml.includes(label),label)
 assert.doesNotMatch(overview,/Total allocated hours|Allocated \(all dates\)|Budget not yet allocated/)
 assert.doesNotMatch(planHtml,/Total allocated|Budget not yet allocated/)
 const hr=listContext('hr')
 const html=renderToStaticMarkup(await CapacityView({ctx:hr.ctx,sp:{project:id,anchor:'2027-01-04'}}))
 for(const label of ['Selected project in this period','45h','80h','Budget not yet allocated','10h','anchor=2027-01-04','Period starting']) assert.ok(html.includes(label),label)
 assert.ok(hr.calls.some(c=>c.name==='capacity_plan' && (c.args as {p_from:string,p_scope:string}).p_from==='2027-01-04' && (c.args as {p_scope:string}).p_scope==='project'))
})

test('overview selects the first future planned week if the current week has no plan',async()=>{
 const {ctx,calls}=detailContext()
 const original=ctx.supabase.rpc.bind(ctx.supabase)
 const future={project_id:id,allocation_id:'plan1',employee_id:personId,planned_minutes:2400,future_minutes:2400,scheduled_minutes:2400,available_minutes:null,working_days:5,from_date:'2027-01-04',to_date:'2027-01-08'}
 Object.assign(ctx.supabase,{rpc(name:string,args:unknown){if(name==='project_allocation_totals')return {range:()=>Promise.resolve({data:[future],error:null})};return (original as Function)(name,args)}})
 const html=renderToStaticMarkup(await ProjectDetail({ctx,id,sp:{}}))
 assert.match(html,/Showing the next planned week/)
 assert.match(html,/value="2027-01-04"/)
 assert.deepEqual(calls.find(c=>c.name==='project_effort_detail')?.args,{p_from:'2027-01-04',p_to:'2027-01-10',p_project:id})
})

test('generated weekly rows render exact final-week hours and deadline shortfall without allocation cards',async()=>{
 const {ctx}=detailContext()
 const originalFrom=ctx.supabase.from.bind(ctx.supabase)
 const originalRpc=ctx.supabase.rpc.bind(ctx.supabase)
 const alloc={id:'plan1',employee_id:personId,from_date:'2027-01-04',to_date:'2027-01-08',hours_per_week:20,note:'Generated',ended_on:null,daily_minutes:{'2027-01-04':240,'2027-01-05':240,'2027-01-06':240,'2027-01-07':240,'2027-01-08':240}}
 const total={project_id:id,allocation_id:'plan1',employee_id:personId,planned_minutes:1200,future_minutes:1200,scheduled_minutes:2400,available_minutes:null,working_days:5,from_date:alloc.from_date,to_date:alloc.to_date}
 Object.assign(ctx.supabase,{
  from(name:string){if(name==='project_allocations')return {select(){return this},eq(){return this},order(){return this},range(){return Promise.resolve({data:[alloc],error:null})}};return (originalFrom as Function)(name)},
  rpc(name:string,args:unknown){if(name==='project_allocation_totals')return {range:()=>Promise.resolve({data:[total],error:null})};return (originalRpc as Function)(name,args)}
 })
 const html=renderToStaticMarkup(await ProjectDetail({ctx,id,sp:{tab:'plan'}}))
 assert.match(html,/<b>20h<\/b>/)
 assert.match(html,/50h could not fit/)
 assert.match(html,/plan will not extend automatically/)
 assert.doesNotMatch(html,/Total allocated|Budget not yet allocated/)
})
