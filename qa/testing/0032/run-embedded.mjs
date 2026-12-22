import { PGlite } from '@electric-sql/pglite';
import fs from 'node:fs/promises';
const repo = process.argv[2];
const db = await PGlite.create({username:'postgres'});
const path = repo+'/supabase/';
async function run(file){
  const sql=(await fs.readFile(path+file,'utf8')).replace(/^\\.*$/gm,'');
  try {
    let results=[];
    let variables={};
    function expand(s){return s.replace(/:'([a-z_]+)'|(?<!:):([a-z_]+)\b/g,(match,q,v)=>{let name=q||v;if(!(name in variables))return match;let value=variables[name];let t=typeof value==='boolean'?value?'t':'f':String(value);return q?"'"+t.replaceAll("'","''")+"'":t;});}
    const chunks=sql.split(/\\gset[^\n]*\n/g);
    for(let i=0;i<chunks.length;i++){
      let chunk=chunks[i];
      if(i===chunks.length-1){if(chunk.trim()) results.push(...await db.exec(expand(chunk)));break;}
      const matches=[...chunk.matchAll(/^select /gmi)]; const pos=matches.at(-1).index;
      let before=chunk.slice(0,pos), statement=chunk.slice(pos);
      if(before.trim()) results.push(...await db.exec(expand(before)));
      const ret=await db.query(expand(statement));
      Object.assign(variables,ret.rows[0]);
    }
    console.log('PASS',file);
    const report=results.filter(r=>r.rows?.some(x=>'pass' in x));
    for(const result of report){const pass=result.rows.filter(x=>x.pass===true).length;console.log('assertions',pass,'/',result.rows.length);if(result.rows.some(x=>x.pass===false)) console.log(JSON.stringify(result.rows.filter(x=>x.pass===false)));}
    if(file.startsWith('tests/') && /^tests\/1\d\d_/.test(file)){
      const result=await db.query('select count(*)::int total, count(*) filter(where pass)::int passed from test.results'); console.log(result.rows);
    }
  } catch (e) {console.error('FAIL',file,e.message,e.detail??'',e.where??'',e.position??'');throw new Error('SQL execution failed: '+file+' '+e.message);}
}
try {
await run('tests/00_supabase_stub.sql');
for(const file of (await fs.readdir(path+'migrations')).sort()) if(file< '0028') await run('migrations/'+file);
await run('tests/30_test_helpers.sql');
for(const f of ['101_update_0019_tests','102_update_0020_tests','103_update_0021_tests','104_update_0022_tests','105_update_0023_tests','106_update_0024_tests','108_update_0026_tests','109_update_0027_tests']) await run('tests/'+f+'.sql');
await run('migrations/0028_role_workspace_permissions.sql');await run('tests/111_update_0028_tests.sql');
await run('tests/112_update_0029_before.sql');await run('migrations/0029_project_creation_returning.sql');await run('tests/112_update_0029_after.sql');
await run('migrations/0030_project_plan_reconciliation.sql');await run('tests/113_update_0030_tests.sql');
await run('migrations/0031_fixed_budget_auto_planning.sql');await run('tests/114_update_0031_tests.sql');
if(process.argv[3]==='new'){await run('migrations/0032_enterprise_business_rules.sql');await run('tests/115_update_0032_tests.sql');}
} finally {await db.close();}
