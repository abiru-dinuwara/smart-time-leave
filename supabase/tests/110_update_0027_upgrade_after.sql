-- Local-only assertions after 0027 upgrades a populated 0026 schema.
do $$ begin if to_regclass('upgrade_original') is null or to_regclass('test.results') is null then raise exception 'Local fixture required'; end if; end $$;
truncate test.results;
select test.ok('Upgrade preserves all four original plan rows and values',
(select count(*)=4 from public.project_allocations where id::text like '27100000-%')
and not exists(select 1 from upgrade_original b left join public.project_allocations a using(id)
where a.id is null or (a.project_id,a.employee_id,a.from_date,a.to_date,a.hours_per_week) is distinct from (b.project_id,b.employee_id,b.from_date,b.to_date,b.hours_per_week)));
select test.ok('Upgrade leaves valid active plan unchanged',(select ended_on is null from public.project_allocations where id=test.up27('b1')));
select test.ok('Upgrade ends previously archived invalid future plan',(select ended_on=public.org_today() from public.project_allocations where id=test.up27('b2')));
select test.ok('Upgrade ends stale unassigned plan prospectively',(select ended_on=public.org_today() from public.project_allocations where id=test.up27('b3')));
select test.ok('Upgrade leaves completed historic plan untouched',(select ended_on is null from public.project_allocations where id=test.up27('b4')));
select test.ok('Upgrade retains original assignments', (select count(*)=3 from public.project_members where project_id::text like '27100000-%'));
