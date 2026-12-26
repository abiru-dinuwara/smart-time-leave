import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import ProjectAvailability, { AvailabilityTable, fetchProjectWeekAvailability, type ProjectWeekAvailability } from '../app/(app)/projects/[id]/ProjectAvailability'
import type { AppContext } from './auth'

const row: ProjectWeekAvailability = {
  employee_id:'a', employee_name:'Alice QA', available_minutes:1800, planned_minutes:1200,
  free_minutes:660, overbooked_minutes:60, pending_risk_minutes:240,
}
test('PM project availability displays net hours, daily overbooking and pending risk, no leave details', () => {
  const html=renderToStaticMarkup(createElement(AvailabilityTable,{rows:[row],error:null}))
  for (const text of ['Alice QA','30h','20h','11h free','1h overbooked','up to 4h','leave reasons and other projects are private']) assert.ok(html.includes(text),text)
  const failed=renderToStaticMarkup(createElement(AvailabilityTable,{rows:[],error:'rpc unavailable'}))
  assert.match(failed,/could not be loaded/)
  assert.doesNotMatch(failed,/0h/)
})

test('availability uses a dedicated bounded project RPC and handles errors', async () => {
  const ranges: number[][]=[]
  const ctx = {rpc(name: string,args: unknown) {
    assert.equal(name,'project_next_week_availability')
    assert.deepEqual(args,{p_project:'project-1'})
    return {range(start:number,end:number){ranges.push([start,end]);return Promise.resolve({data:start===0?Array.from({length:500},(_,i)=>({...row,employee_id:String(i)})):[row],error:null})}}
  }} as unknown as AppContext['supabase']
  const result=await fetchProjectWeekAvailability(ctx,'project-1')
  assert.equal(result.rows.length,501)
  assert.deepEqual(ranges,[[0,499],[500,999]])
  const unavailable={rpc(){return {range(){return Promise.resolve({data:null,error:{message:'Permission denied'}})}}}} as unknown as AppContext['supabase']
  assert.deepEqual(await fetchProjectWeekAvailability(unavailable,'project-1'),{rows:[],error:'Permission denied'})
})

test('only an active project owner PM may render the scoped availability UI', async () => {
  const project={id:'p',pm_id:'owner',status:'active',start_date:null,deadline:null}
  const ctx=(role:string,id:string)=>({profile:{role,id},today:'2026-12-26',supabase:new Proxy({}, {get(){throw new Error('unexpected query')}})}) as unknown as AppContext
  for (const role of ['employee','leader','manager','hr','chro','ceo','admin']) {
    assert.equal(await ProjectAvailability({ctx:ctx(role,'owner'),project}),null)
  }
  assert.equal(await ProjectAvailability({ctx:ctx('pm','other'),project}),null)
  assert.equal(await ProjectAvailability({ctx:ctx('pm','owner'),project:{...project,status:'archived'}}),null)
  const outside=await ProjectAvailability({ctx:ctx('pm','owner'),project:{...project,deadline:'2026-12-27'}})
  assert.match(renderToStaticMarkup(outside),/Outside this project/)
})

test('migration preserves project scope and existing capacity permissions (static guard review)', () => {
  const sql=readFileSync('supabase/migrations/0033_pm_project_week_availability.sql','utf8')
  assert.match(sql,/security definer set search_path = ''/)
  assert.match(sql,/not public.is_member\(\) or not public.is_role\('pm'\)/)
  assert.match(sql,/p.id = p_project and p.pm_id = me and p.status = 'active'/)
  assert.match(sql,/m.project_id = p_project and m.employee_id = e.id and m.active/)
  assert.match(sql,/public\._capacity_leave_minutes/)
  assert.match(sql,/public\._allocated_minutes_by_project/)
  assert.match(sql,/sum\(greatest\(0,i.available-i.planned\)\)/)
  assert.match(sql,/revoke all on function public.project_next_week_availability\(uuid\) from public, anon, authenticated, service_role/)
  assert.doesNotMatch(sql,/create or replace function public\.capacity_(forecast|plan)/)
})

test('leadership summary uses actual approved-work utilisation and denies unrelated roles before querying', async () => {
  const { UtilisationSection }=await import('../app/(app)/_dashboard/OrgSections')
  const calls: unknown[]=[]
  const supabase = {async rpc(name: string,args:unknown) {
    assert.equal(name,'utilisation_overview')
    calls.push(args)
    return {data:{worked_minutes:1800,available_minutes:2400,scheduled_minutes:3000,leave_minutes:600,planned_minutes:2100},error:null}
  }}
  const ctx=(role:string)=>({profile:{role},today:'2026-12-26',supabase}) as unknown as AppContext
  for(const role of ['ceo','chro']) {
    const html=renderToStaticMarkup(await UtilisationSection({ctx:ctx(role)}))
    for(const label of ['Workforce utilisation','75%','40h','30h','/insights']) assert.ok(html.includes(label),label)
  }
  for(const role of ['employee','leader','pm','manager','hr','admin']) assert.equal(await UtilisationSection({ctx:ctx(role)}),null)
  assert.deepEqual(calls,Array(2).fill({p_from:'2026-12-01',p_to:'2026-12-26',p_unit:'week'}))
})
