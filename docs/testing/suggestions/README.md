# Suggestion validation evidence

These are automated results from the corrected source. They are not the five real-account manual test results.

- `before-fix-database.log`: the new 18-check reproducer on updates through 0025; six failed assertions expose two underlying bugs and their downstream effects.
- `database-results.log`: 298 passing assertions after 0026 across six suites, plus migration reapply and read-only verification.
- `unit-tests.log`: 363 passing unit tests. Command: `node --import tsx --test 'src/**/*.test.ts'` from the project root. The equivalent npm script used an IPC pipe unavailable in this execution environment, so the Node loader ran the same test files directly.
- `typecheck.log`: empty output means `tsc --noEmit` succeeded.
- `production-build.log`: successful production Next.js build.
- `results-summary.json`: machine-readable counts and limitations.

To rerun the embedded database checks from the project root:

```bash
npm install --prefix docs/testing/suggestions --ignore-scripts --no-audit --no-fund
node docs/testing/suggestions/run-db.mjs supabase/tests/101_update_0019_tests.sql supabase/tests/102_update_0020_tests.sql supabase/tests/104_update_0022_tests.sql supabase/tests/106_update_0024_tests.sql supabase/tests/107_update_0025_tests.sql supabase/tests/108_update_0026_tests.sql
```

This creates a temporary in-memory database, applies the project SQL migrations and authenticates fixture users through the local test stub. It does not connect to your Supabase project or Google. Set `STLA_MAX_MIGRATION=25` and run only `108_update_0026_tests.sql` to reproduce the original failures. On Windows set the environment variable using the syntax of your shell.

The harness implements psql output directives and `\gset` variables used by the SQL suites. It restores the original postgres session explicitly because PGlite RESET SESSION AUTHORIZATION behaves differently. It omits the final SQL failure-raising block only where needed to collect all assertions, then exits nonzero for any failed assertion or SQL error.

For native PostgreSQL, use the existing `supabase/tests/run_local_tests.sh` on a throwaway local database, as its own instructions require. It includes 0026 and its idempotent second application. That native shell runner and simultaneous-concurrency stress tests were not run in this environment.
