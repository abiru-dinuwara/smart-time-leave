# Update 0025 — Close anonymous access to database functions (security fix)

## What was wrong
PostgreSQL gives every new function an EXECUTE grant to PUBLIC, which includes the signed-out `anon`
role of the Supabase web API. Update 0002 tried to remove that default for the `public` schema, but a
per-schema default cannot remove PostgreSQL's built-in PUBLIC grant, so every function added after 0002
stayed callable by anyone who holds the public key (19 normal functions and 10 trigger functions).

The serious case was `approval_routing_issues()`. It skipped its own permission check when there was no
sign-in, so a request with only the public key returned every active employee's name, role and profile id
plus the ids and dates of pending leave, timesheet and cancellation requests. The other 18 functions
refused a signed-out caller, so they leaked nothing, but they should not have been reachable at all.

## What 0025 does
1. Removes PUBLIC and `anon` EXECUTE from every function the project owns in `public`. Signed-in users and
   the server-side service role keep exactly the access they had.
2. Keeps one anonymous entry point: `calendar_feed(text)` (the secret-link calendar feed; it returns nothing
   without a valid token).
3. Turns off the PostgreSQL PUBLIC default for functions created from now on. A new function is private
   until a migration grants it, for example `grant execute on function public.f(args) to authenticated;`.
4. `approval_routing_issues()` now refuses a call with no sign-in. Only a trusted database session (SQL
   editor, migrations) may call it without one.
5. Stops and changes nothing if any function is still open to the public afterwards.

## How to apply
Back up, run `supabase/migrations/0025_close_anonymous_function_access.sql` on its own (needs 0023). It is safe
to run twice. There is no rollback script on purpose: reversing it would re-open the leak. No application
deploy is needed.

On the live project this was applied on 2026-12-18 under the name `0024_close_anonymous_function_access`. The
file is numbered 0025 here because update 0024 is now the schedule-refresh update. The two do not depend on
each other and can be applied in either order; the live project must NOT run the 0025 file's content again
under a new name unless you want to re-check it (it is harmless if you do).

## How to check
* In the SQL editor: `select proname from pg_proc where pronamespace = 'public'::regnamespace and has_function_privilege('anon', oid, 'execute');` returns only `calendar_feed`.
* Supabase dashboard, Advisors, Security: the only "Public can execute SECURITY DEFINER function" warning left is `calendar_feed`.
* Signed out, `POST /rest/v1/rpc/approval_routing_issues` answers 401 or 403.

## Tests
`supabase/tests/107_update_0025_tests.sql` (18 checks) runs inside `run_local_tests.sh`: nothing open to PUBLIC,
only `calendar_feed` open to anon, new functions private by default, anonymous calls refused, the function's own
guard, and every function the app calls still runnable by signed-in users. The test schema now opts back in to
PUBLIC execute (`30_test_helpers.sql`) because test helpers are called as every role.

## Known follow-up
Signed-in users can still call internal helpers such as `_can_read_profile` through the web API (they refuse
or return only what the caller may see). Tightening those is a separate, larger change.
