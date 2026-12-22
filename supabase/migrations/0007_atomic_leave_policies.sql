begin;

create or replace function public.save_leave_policies(p_policies jsonb) returns void
language plpgsql security invoker set search_path = '' as $$
declare
  policy_count int := cardinality(enum_range(null::public.leave_type));
  updated_count int;
begin
  if not public.is_role('admin', 'hr') then
    raise exception 'Only HR or administrators can save leave policies.';
  end if;
  if jsonb_typeof(p_policies) is distinct from 'array' then
    raise exception 'Send the full set of leave policies.';
  end if;
  if jsonb_array_length(p_policies) <> policy_count or exists (
    select 1
    from jsonb_to_recordset(p_policies) as p(type public.leave_type, days_per_year numeric, note text)
    where p.type is null or p.days_per_year not between 0 and 365 or p.note is null or length(p.note) > 300
  ) then
    raise exception 'Enter a valid allowance and note for every leave type.';
  end if;

  update public.leave_policies as current_policy
     set days_per_year = p.days_per_year, note = p.note
    from jsonb_to_recordset(p_policies) as p(type public.leave_type, days_per_year numeric, note text)
   where current_policy.type = p.type;
  get diagnostics updated_count = row_count;
  if updated_count <> policy_count then
    raise exception 'Send one policy for each leave type.';
  end if;
end $$;

revoke all on function public.save_leave_policies(jsonb) from public, anon;
grant execute on function public.save_leave_policies(jsonb) to authenticated;

commit;
