# UPDATE 0012 — In-App Account Creation: Root Cause, Fix and Verification

## 1. Root cause analysis

**Reported:** People Management showed *"Account creation is not configured on this server (no server-only
SUPABASE_SERVICE_ROLE_KEY is set)"*, although `SUPABASE_SERVICE_ROLE_KEY` had been added in Vercel and the app redeployed.

**What was verified in the code:**

| Area | Finding |
|---|---|
| Where the message comes from | `adminAuthStatus()` returned `missing`. In the previous 0012 build that happened **only** when `process.env.SUPABASE_SERVICE_ROLE_KEY` and `process.env.SUPABASE_SECRET_KEY` were both absent or blank **inside the running server function**. |
| Build-time vs runtime | Confirmed in the compiled server bundle that the variable is read at runtime (`process.env.SUPABASE_SERVICE_ROLE_KEY` is not inlined). `/people` is dynamically rendered. A value set in Vercel is seen by any deployment created after it was saved. |
| Account-creation workflow | Already present and sound: `requireAdmin()` (signed in and `is_active_admin()` in the database), validation, a duplicate check across profiles and Auth users, `auth.admin.createUser()`, profile created by the existing `handle_new_user` trigger, role / approver / details set with the admin's own session under RLS, audit, and removal of the new sign-in on failure. |
| Database | No defect. Trigger, RLS, hierarchy validation, `admin_email_in_use`, `admin_record_account_created` and cascade on delete all behave correctly (37 new provisioning checks). |

**Conclusion.** The application read the correct variable name at the correct time. The message means the
deployment that served the page had **no non-empty variable named exactly `SUPABASE_SERVICE_ROLE_KEY` or
`SUPABASE_SECRET_KEY`** in its runtime. I cannot read your Vercel project from here, so I cannot say which of the
following it was. These are the causes that produce exactly this result:

1. The variable was saved for a different Vercel environment (for example Preview only) than the deployment being viewed (Production).
2. The variable name differs: a `NEXT_PUBLIC_` prefix, a typo, a trailing space, or a prefix added by the Vercel Supabase integration (for example `MYAPP_SUPABASE_SERVICE_ROLE_KEY`).
3. The value is empty, or contains only spaces or quotes.
4. The variable was added to a different Vercel project, or the URL being viewed is an older deployment created before the variable existed.

**The defect in the application** was that it could not tell these cases apart. It gave one generic message,
it could not check whether a present key actually works, and it had no way to show the owner what the running
deployment really sees. Repeating "set the variable" does not help when the owner believes it is set. That is now fixed.

## 2. What was changed

* **Diagnostics from the running deployment** (People Management, System Administrator only). The panel shows:
  * the Vercel environment and commit of the deployment serving the page;
  * for each key variable: not present / present but **empty** / present and which **kind** of key it holds
    (secret, service_role, publishable, anon, unrecognised);
  * whether quotes, `Bearer ` or spaces had to be removed from the value;
  * the Supabase project of `NEXT_PUBLIC_SUPABASE_URL`, and whether `SUPABASE_URL` or a legacy key points to a different project;
  * **similar variable names** that exist but are not used (for example `NEXT_PUBLIC_SUPABASE_SERVICE_ROLE_KEY`,
    `SUPABASE_SERVICE_ROLE_KEY␠`), with a security warning when a key appears under a `NEXT_PUBLIC_` name.

  Only names, kinds and yes/no facts are shown. Values never leave the server.
* **"Test setup with Supabase" button:** a live, read-only call (`auth.admin.listUsers`, one row) that separates
  *configured* from *actually accepted by this project's Supabase Auth*.
* **Key handling** (`src/lib/supabase/admin-config.ts`, `admin.ts`):
  * Precedence: `SUPABASE_SERVICE_ROLE_KEY`, then `SUPABASE_SECRET_KEY`. The first variable holding a valid
    privileged key is used.
  * Accepted key types: `sb_secret_…` and legacy `service_role` JWT.
  * Pasted quotes, a `Bearer ` prefix and line breaks are tolerated.
  * Project consistency is checked.
  * `import 'server-only'` makes the build fail if the module reaches browser code (tested).
  * The client is created with no session persistence, no token refresh and no cookies, so the admin's own session is never affected.
* **Specific errors**, never containing keys: missing / empty / invalid / wrong project / key rejected by Supabase /
  duplicate email / weak password (Supabase policy) / invalid email / domain restriction / rate limit / network.
  Each failure is logged on the server as `[account-creation] step=… category=…` with key-like text redacted.
* **Provisioning workflow:**
  * Account status (active / inactive) can be chosen at creation.
  * The approver is checked (exists, active, correct role) **before** anything is created.
  * After configuring, the saved role, approver, status and time tracking are **read back and compared**.
  * On any failure, **only** the sign-in just created is removed. Existing accounts are never touched.
  * Success is reported only after every step, including the audit entry.
* **Form:** show / hide password, status checkbox, clearer password hint. The roles and the approver list still come from the database.

No database migration was needed. Policies are unchanged: activation without an approver is allowed (that user
cannot submit until one is assigned), new accounts start as Employee with no elevated privilege, the password rule
is unchanged (12–128 characters, plus Supabase's own policy), and email confirmation is still `email_confirm: true`
for administrator-created accounts (as before).

## 3. Vercel configuration (placeholders only)

1. Supabase → **Project Settings → API keys** → **Secret keys** → copy a secret key (`sb_secret_…`), or the legacy
   `service_role` key. It must come from the **same project** as `NEXT_PUBLIC_SUPABASE_URL`.
2. Vercel → your project → **Settings → Environment Variables** → **Add**:
   * Key: `SUPABASE_SERVICE_ROLE_KEY` (exactly; no `NEXT_PUBLIC_`, no spaces)
   * Value: `YOUR-SERVER-ONLY-SECRET-KEY` (paste the key itself, without quotes)
   * Environments: tick **Production** (and **Preview** if you test on preview URLs)
   * Mark it **Sensitive**.
3. If a variable such as `NEXT_PUBLIC_SUPABASE_SERVICE_ROLE_KEY` exists, **delete it** and **rotate** that key in Supabase.
4. **Deployments → … → Redeploy** the latest Production deployment (a new deployment is required for new variables).
5. Open the **production URL** → sign in as the System Administrator → **People Management**:
   * If **Create account** is shown, click **Account-creation setup → Test setup with Supabase**. It must say
     *"Supabase Authentication accepted the key…"*.
   * If not, the panel states which of the causes in §1 applies. Its environment and commit lines confirm you are
     looking at the deployment you just made.

## 4. Verification

**Executed here:**

| Check | Result |
|---|---|
| `src/lib/update-0012.test.ts`: key kinds, paste clean-up, missing / empty / invalid / ok / no public config, precedence, project mismatch, near-miss and `NEXT_PUBLIC_` names, no key in any message or diagnostics object, error classification | 10 / 10 pass |
| `src/lib/supabase/admin-auth.test.ts`: the **real installed** `@supabase/supabase-js` against a local stand-in for the Auth admin endpoint. Key sent as `apikey` + `Bearer` for both key formats, no cookies, no role in Auth metadata; real SDK errors for duplicate (422), weak password, invalid email, invalid key (401), not admin (403), database refusal (500), rate limit (429), unreachable host map to the right message | 10 / 10 pass |
| `supabase/tests/95_account_provisioning_tests.sql` (run as signed-in roles): trigger makes exactly one Employee profile; metadata cannot set a role; domain restriction refused; duplicate email blocked; admin configures Employee / PM / HR / inactive / no-approver accounts; wrong or non-existent approver refused and nothing changed; audit entries; HR, CHRO, CEO, PM, the new user and an inactive admin cannot provision; new users have the right permissions (employee submits leave and sees only their own data, PM creates a project, inactive user is not a member, no-approver user is blocked with an explanation, manager sees the request); compensation removes only the new account; existing accounts unchanged | 37 / 37 pass |
| Full database suite (all updates, upgrade and fresh paths, rollback round trip) | all pass |
| Type check, production build | pass |
| Build fails if the privileged module is imported into a client component | confirmed |
| Browser bundles contain no key variable name or key prefix | 0 matches |
| `scripts/verify-account-creation.mjs` against a local stand-in (accepted key / rejected key) | correct output and exit codes |

**Not executed (requires your staging environment):** a real Supabase project, real keys, the deployed app in a browser.

**Staging acceptance test:**

1. `NEXT_PUBLIC_SUPABASE_URL=… NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY=… SUPABASE_SERVICE_ROLE_KEY=… node scripts/verify-account-creation.mjs --create-test-user qa.tmp@yourdomain`
   This creates a temporary user, signs in as it, reads its profile under RLS, then deletes it.
2. In the app, as the System Administrator: create an Employee with an approver. They appear in the list with the
   right role and status, and you stay signed in.
3. Sign in as the new user in a private window. They see Employee pages and can submit leave to their approver.
4. Repeat for one other role (for example Project Manager), and once with "Active" unticked (the user cannot use the app).
5. Try the same email again: refused, nothing created.

**Status:** fixed in code and verified locally. **Live end-to-end verification on your deployment is still
required**, so this is not reported as fully verified.
