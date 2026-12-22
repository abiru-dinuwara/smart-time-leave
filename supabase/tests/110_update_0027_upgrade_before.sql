-- Local fixture ONLY, before 0027; creates 3 projects and 4 pre-existing allocations.
do $$ begin
  if to_regclass('test.results') is null or exists(select 1 from pg_roles where rolname in ('supabase_admin','supabase_auth_admin')) then raise exception 'Local DB only'; end if;
end $$;
create or replace function test.up27(s text) returns uuid language sql immutable as $$
select ('27100000-0000-0000-0000-0000000000'||s)::uuid $$;
update public.org_settings set allowed_email_domain=null where id;
insert into auth.users(id,email,raw_user_meta_data) values
(test.up27('d1'),'pm27upgrade@test.local','{"full_name":"Upgrade owner"}'),
(test.up27('e1'),'emp27upgrade@test.local','{"full_name":"Upgrade employee"}');
select public.operator_set_role(test.up27('d1'),'pm',null,'local');
insert into public.projects(id,code,name,pm_id,status) values
(test.up27('a1'),'UP27A','Active',test.up27('d1'),'active'),
(test.up27('a2'),'UP27B','Archived',test.up27('d1'),'archived'),
(test.up27('a3'),'UP27C','Inactive member',test.up27('d1'),'active');
insert into public.project_members(project_id,employee_id,active,unassigned_at) values
(test.up27('a1'),test.up27('e1'),true,null),
(test.up27('a2'),test.up27('e1'),true,null),
(test.up27('a3'),test.up27('e1'),false,now());
insert into public.project_allocations(id,project_id,employee_id,from_date,to_date,hours_per_week) values
(test.up27('b1'),test.up27('a1'),test.up27('e1'),public.org_today()+1,public.org_today()+7,10),
(test.up27('b2'),test.up27('a2'),test.up27('e1'),public.org_today()+1,public.org_today()+7,10),
(test.up27('b3'),test.up27('a3'),test.up27('e1'),public.org_today()-7,public.org_today()+7,10),
(test.up27('b4'),test.up27('a2'),test.up27('e1'),public.org_today()-14,public.org_today()-8,10);
create temporary table upgrade_original as select id,project_id,employee_id,from_date,to_date,hours_per_week from public.project_allocations where id::text like '27100000-%';
