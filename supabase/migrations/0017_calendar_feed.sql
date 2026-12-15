-- =====================================================================
-- 0017 — Leave in my calendar: private calendar feed link (UPDATE 0017)
--
-- PREREQUISITES
--   * 0001 … 0016 applied. This file STOPS, changing nothing, if 0016 is
--     missing or if 0017 has already been applied.
--   * Take a backup first and rehearse on a staging copy.
--
-- One transaction. It only ADDS one table and three functions. No existing
-- table, row, function or permission is changed.
--
-- WHAT IT DOES
--   Each person can create ONE private link that Google Calendar, Outlook or
--   Apple Calendar can subscribe to. The link shows that person's own
--   approved and pending leave and the company holidays, and nothing else:
--   no reasons, no decision notes, no names of other people.
--     * calendar_feeds        the link's secret token, readable only by its owner
--     * rotate_calendar_feed()   creates or replaces the token (the old link stops)
--     * revoke_calendar_feed()   switches the link off
--     * calendar_feed(token)     what the calendar app reads (no sign-in: the
--                                token is the key; a wrong token returns nothing)
-- =====================================================================
begin;

do $pre$
begin
  if to_regclass('public.calendar_links') is null then
    raise exception 'UPDATE 0017 STOPPED — nothing was changed. Apply 0016_calendar_link.sql first.';
  end if;
  if to_regclass('public.calendar_feeds') is not null then
    raise exception 'UPDATE 0017 STOPPED — nothing was changed. 0017 has already been applied to this database.';
  end if;
end $pre$;

create table public.calendar_feeds (
  user_id    uuid primary key references public.profiles(id) on delete cascade,
  token      text not null unique,
  created_at timestamptz not null default now(),
  constraint calendar_feeds_token_chk check (token ~ '^[0-9a-f]{64}$')
);
alter table public.calendar_feeds enable row level security;
revoke all on public.calendar_feeds from public, anon, authenticated;
grant select on public.calendar_feeds to authenticated;
create policy calendar_feeds_own on public.calendar_feeds
  for select to authenticated using (user_id = auth.uid());

create function public.rotate_calendar_feed()
returns text language plpgsql security definer set search_path = '' as $$
declare
  t text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
  if auth.uid() is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  insert into public.calendar_feeds(user_id, token) values (auth.uid(), t)
  on conflict (user_id) do update set token = excluded.token, created_at = now();
  return t;
end $$;
revoke all on function public.rotate_calendar_feed() from public, anon;
grant execute on function public.rotate_calendar_feed() to authenticated;

create function public.revoke_calendar_feed()
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() then raise exception 'Not allowed.'; end if;
  delete from public.calendar_feeds where user_id = auth.uid();
end $$;
revoke all on function public.revoke_calendar_feed() from public, anon;
grant execute on function public.revoke_calendar_feed() to authenticated;

-- Read by the calendar app with the token only. A valid token always returns a first 'ok' row (so an
-- empty calendar is told apart from a wrong token), then the owner's own leave (approved or
-- pending, from 90 days ago to 400 days ahead) and the company holidays in the same window.
create function public.calendar_feed(p_token text)
returns table(kind text, uid text, title text, start_date date, end_date date, status text, half text)
language plpgsql stable security definer set search_path = '' as $$
declare
  owner uuid;
  lo date := public.org_today() - 90;
  hi date := public.org_today() + 400;
begin
  if p_token is null or p_token !~ '^[0-9a-f]{64}$' then return; end if;
  select f.user_id into owner from public.calendar_feeds f
   where f.token = p_token
     and exists (select 1 from public.profiles p where p.id = f.user_id and p.active);
  if owner is null then return; end if;

  return query
  select 'ok'::text, 'ok'::text, ''::text, lo, lo, 'approved'::text, 'none'::text   -- marks a valid token
  union all
  select 'leave'::text, l.id::text,
         case l.type::text when 'annual' then 'Annual leave' when 'sick' then 'Sick leave' when 'casual' then 'Casual leave'
                           when 'unpaid' then 'Unpaid leave' when 'compassionate' then 'Compassionate leave' else 'Leave' end,
         l.start_date, l.end_date, l.status::text, l.half
    from public.leave_requests l
   where l.user_id = owner and l.status in ('approved', 'pending')
     and l.end_date >= lo and l.start_date <= hi
  union all
  select 'holiday'::text, h.id::text, h.name, h.holiday_date, h.holiday_date, 'approved'::text, 'none'::text
    from public.holidays h
   where h.holiday_date between lo and hi
  order by 4, 3;
end $$;
revoke all on function public.calendar_feed(text) from public;
grant execute on function public.calendar_feed(text) to anon, authenticated;

do $sum$
begin
  raise notice 'UPDATE 0017 applied: private calendar feed (calendar_feeds, rotate_calendar_feed, revoke_calendar_feed, calendar_feed).';
end $sum$;

commit;

notify pgrst, 'reload schema';
