-- Local only; after migration 0029. Run with 109 and 111 fixture data.
do $$ begin
  if to_regclass('test.results') is null or exists(select 1 from pg_roles where rolname in ('supabase_admin','supabase_auth_admin')) then raise exception 'Local database only.'; end if;
end $$;
truncate test.results;
select test.login(test.pm27('d1')); set role authenticated;
-- Same shape as the Supabase server action: insert all fields and return ID.
select test.noerr('Active PM can create project and receive returned ID',
   $outer$do $body$ declare new_id uuid; begin
    insert into public.projects(code,name,description,pm_id,start_date,deadline,planned_hours,prior_hours)
    values('NEW29OK','After repair','Local test',auth.uid(),public.org_today(),public.org_today()+30,20,0)
    returning id into new_id;
    if new_id is null then raise exception 'No returned ID'; end if;
  end $body$ $outer$);
select test.ok('New project visible with correct owner and planned hours',
  exists(select 1 from public.projects where code='NEW29OK' and pm_id=auth.uid() and planned_hours=20));
select test.noerr('Owner update returns ID',
  $$update public.projects set name='After repair edited' where code='NEW29OK' returning id$$);
select test.err('PM cannot insert project with another owner',
  $$insert into public.projects(code,name,pm_id) values('NEW29BAD','Wrong owner',test.pm27('d2')) returning id$$,
  'row-level security');
select test.ok('PM cannot read unrelated project',not exists(select 1 from public.projects where id=test.pm27('fb')));
select test.err('Duplicate project code remains blocked',
  $$insert into public.projects(code,name,pm_id) values('NEW29OK','Duplicate',auth.uid()) returning id$$,'duplicate key|unique constraint');
reset role; select test.logout();
-- Each non-PM role is denied even with pm_id set to their own ID.
select test.login(test.pm27('e1')); set role authenticated;
select test.err('Employee cannot create a project',
  $$insert into public.projects(code,name,pm_id) values('BAD29E1','Denied',auth.uid()) returning id$$,
  'row-level security');
select test.ok('Employee cannot read unassigned new PM project',not exists(select 1 from public.projects where code='NEW29OK'));
reset role; select test.logout();
select test.login(test.pm27('c4')); set role authenticated;
select test.err('Team Leader cannot create a project',
  $$insert into public.projects(code,name,pm_id) values('BAD29C4','Denied',auth.uid()) returning id$$,
  'row-level security');
select test.ok('Team Leader cannot read unassigned new PM project',not exists(select 1 from public.projects where code='NEW29OK'));
reset role; select test.logout();
select test.login(test.pm27('b1')); set role authenticated;
select test.err('Manager cannot create a project',
  $$insert into public.projects(code,name,pm_id) values('BAD29B1','Denied',auth.uid()) returning id$$,
  'row-level security');
reset role; select test.logout();
select test.login(test.pm27('a1')); set role authenticated;
select test.err('HR cannot create a project',
  $$insert into public.projects(code,name,pm_id) values('BAD29A1','Denied',auth.uid()) returning id$$,
  'row-level security');
select test.ok('HR retains authorised project read access',exists(select 1 from public.projects where code='NEW29OK'));
reset role; select test.logout();
select test.login(test.pm27('c2')); set role authenticated;
select test.err('CHRO cannot create a project',
  $$insert into public.projects(code,name,pm_id) values('BAD29C2','Denied',auth.uid()) returning id$$,
  'row-level security');
select test.ok('CHRO retains authorised project read access',exists(select 1 from public.projects where code='NEW29OK'));
reset role; select test.logout();
select test.login(test.pm27('c1')); set role authenticated;
select test.err('CEO cannot create a project',
  $$insert into public.projects(code,name,pm_id) values('BAD29C1','Denied',auth.uid()) returning id$$,
  'row-level security');
select test.ok('CEO cannot read unassigned new PM project',not exists(select 1 from public.projects where code='NEW29OK'));
select test.ok('CEO retains aggregate catalogue access',exists(select 1 from public.executive_project_catalog() where code='NEW29OK'));
reset role; select test.logout();
select test.login(test.pm27('c3')); set role authenticated;
select test.err('System Administrator cannot create a project',
  $$insert into public.projects(code,name,pm_id) values('BAD29C3','Denied',auth.uid()) returning id$$,
  'row-level security');
select test.ok('System Administrator cannot read unassigned new PM project',not exists(select 1 from public.projects where code='NEW29OK'));
reset role; select test.logout();
select test.login(test.pm27('d2')); set role authenticated;
select test.err('Former PM cannot create a project',
  $$insert into public.projects(code,name,pm_id) values('BAD29D2','Denied',auth.uid()) returning id$$,
  'row-level security');
select test.ok('Former PM ownership alone does not grant access',not exists(select 1 from public.projects where id=test.pm27('fb')));
reset role; select test.logout();
select test.ok('Exactly one successful new project exists',(select count(*)=1 from public.projects where code='NEW29OK'));
select test.ok('Denied creation attempts left no data',not exists(select 1 from public.projects where code like 'BAD29%' or code='NEW29BAD'));
do $$ begin if exists(select 1 from test.results where not pass) then raise exception 'UPDATE 0029 assertion failed'; end if; end $$;
