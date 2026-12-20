import { PGlite } from '@electric-sql/pglite';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const root=path.resolve(process.env.STLA_PROJECT_ROOT ?? fileURLToPath(new URL('../../../', import.meta.url)));
const db=new PGlite();
const clean=s=>s.split('\n').filter(l=>!l.trimStart().startsWith('\\')).join('\n');
const variables = {};
const subst = s => s.replace(/:'([A-Za-z_]\w*)'/g, (_, k) => "'" + String(variables[k]).replaceAll("'", "''") + "'")
  .replace(/(?<!:):([A-Za-z_]\w*)/g, (_, k) => k in variables ? String(variables[k]) : ':' + k);
async function execPsql(source) {
  const parts = clean(source).split(/\\gset[^\n]*/);
  for (let i=0; i<parts.length; i++) {
    const sql=subst(parts[i]).trim();
    if (!sql) continue;
    const results=await db.exec(sql + (i < parts.length-1 ? ';' : ''));
    if (i < parts.length-1) {
      for (const [k,v] of Object.entries(results.at(-1)?.rows[0] ?? {})) variables[k] = typeof v === 'boolean' ? v ? 't' : 'f' : v;
    }
  }
}
try {
 await db.waitReady;
 await db.exec(clean(fs.readFileSync(path.join(root,'supabase/tests/00_supabase_stub.sql'),'utf8')));
 for(const f of fs.readdirSync(path.join(root,'supabase/migrations')).sort()) {
  if(!f.endsWith('.sql') || (process.env.STLA_MAX_MIGRATION && Number(f.slice(0,4))>Number(process.env.STLA_MAX_MIGRATION))) continue;
  await db.exec(fs.readFileSync(path.join(root,'supabase/migrations',f),'utf8'));
  console.log('APPLIED',f);
 }
 await db.exec(clean(fs.readFileSync(path.join(root,'supabase/tests/30_test_helpers.sql'),'utf8')));
 if (!process.env.STLA_MAX_MIGRATION || Number(process.env.STLA_MAX_MIGRATION) >= 26) {
  await db.exec(fs.readFileSync(path.join(root,'supabase/migrations/0026_suggestion_review_guards.sql'),'utf8'));
  const checks=await db.exec(fs.readFileSync(path.join(root,'supabase/tests/verify_0026_supabase.sql'),'utf8'));
  if(checks[0].rows.length !== 5 || checks[0].rows.some(r=>!r.ready)) throw new Error('0026 deployment verification failed');
  if(checks[1].rows.some(r=>r.anon_execute || (r.employee_execute && !r.function_name.startsWith('accept_timesheet_suggestion(')))) throw new Error('0026 function privileges failed');
  console.log('VERIFIED: 0026 can be applied twice; all five deployment checks and function privileges pass.');
 }
 for (const f of process.argv.slice(2)) {
  let error;
  // PGlite's RESET SESSION AUTHORIZATION does not restore the original login.
  // Explicitly restore postgres, matching the initial role of this throwaway DB.
  const source = fs.readFileSync(path.resolve(root,f),'utf8')
    .replace(/reset session authorization;/gi, 'set session authorization postgres;')
    .replace(/do \$\$ begin\s+if exists\(select 1 from test.results where not pass\)[\s\S]*?end \$\$;\s*$/, '');
  try { await execPsql(source); } catch(e) { error=e; }
  const {rows}=await db.query('select name,pass,detail from test.results order by n');
  console.log(JSON.stringify({suite:f,results:rows},null,2));
  if(rows.some(r=>!r.pass) || error) process.exitCode=1;
  if(error) { console.error(error.message, error.where??''); break; }
 }
} catch(e) { console.error(e.message, e.detail??'', e.where??''); process.exitCode=1; }
finally { await db.close(); }
