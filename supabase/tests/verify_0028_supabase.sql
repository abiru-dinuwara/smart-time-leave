-- Safe, read-only schema checks for a real database AFTER applying migration 0028.
-- These checks do not exercise actual user sessions; use the local 111 tests for that.
select 'executive report available' as check_name,
  to_regprocedure('public.executive_project_effort(date,date,uuid)') is not null as pass
union all select 'aggregate catalogue available', to_regprocedure('public.executive_project_catalog()') is not null
union all select 'assignment filter available', to_regprocedure('public.project_candidate_departments(uuid)') is not null
union all select 'anonymous cannot execute executive reports',
  not has_function_privilege('anon','public.executive_project_effort(date,date,uuid)','execute')
  and not has_function_privilege('anon','public.executive_project_catalog()','execute')
union all select 'CEO removed from raw business table policies',
  not exists(select 1 from pg_policies where schemaname='public' and policyname in
    ('dts_read','ews_read','lcr_read','lcons_read','lr_read','ltr_read','project_allocations_read','pm_read','te_read','tlc_read','tr_read')
    and qual like '%ceo%');
