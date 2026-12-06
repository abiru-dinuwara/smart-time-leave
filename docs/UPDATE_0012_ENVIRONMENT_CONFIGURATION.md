# UPDATE 0012 — Environment Configuration

Placeholders only. **Never** put real keys in the repository, in chat, in tickets or in screenshots.
Template: `.env.example` (copy to `.env.local` for local development. `.env.local` is git-ignored).

| Variable | Required | Where it runs | Value |
|---|---|---|---|
| `NEXT_PUBLIC_SUPABASE_URL` | Yes | browser + server | `https://YOUR-PROJECT-ID.supabase.co` |
| `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` | Yes (or the legacy anon key below) | browser + server | `YOUR-PUBLISHABLE-KEY` (`sb_publishable_…`) |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` | Only for older projects without a publishable key | browser + server | `YOUR-LEGACY-ANON-KEY` |
| `SUPABASE_SERVICE_ROLE_KEY` (or `SUPABASE_SECRET_KEY`) | **Required for in-app account creation** (STLA-104 / 108). Precedence: `SUPABASE_SERVICE_ROLE_KEY`, then `SUPABASE_SECRET_KEY` | **server only** | `YOUR-SERVER-ONLY-SECRET-KEY` (`sb_secret_…` or the legacy `service_role` JWT) |

No new variable was added in update 0012.

## Account creation (STLA-104 / STLA-108)

> Step-by-step Vercel setup, root cause analysis and the staging acceptance test: **`docs/UPDATE_0012_ACCOUNT_CREATION.md`**.
> People Management now shows a setup panel built from the running deployment and a **Test setup with Supabase** button.

The System Administrator's **Create account** button appears only when the server has a valid secret key. People
Management now says which of these applies, without showing any key:

* **not set:** no `SUPABASE_SERVICE_ROLE_KEY` / `SUPABASE_SECRET_KEY` on the server;
* **not a secret key:** a value is set but it is not a secret or service-role key (for example the publishable key
  was pasted by mistake);
* **public configuration missing:** the URL / publishable key are not configured.

To enable it:

1. Supabase → **Project Settings → API keys** → copy the **secret** key (`sb_secret_…`). On older projects, copy
   the legacy `service_role` key.
2. Hosting provider (for example Vercel → Project → Settings → Environment Variables): add
   `SUPABASE_SERVICE_ROLE_KEY` = *(the secret key)* for the Production (and, if needed, Preview) environment.
   **No `NEXT_PUBLIC_` prefix.** Mark it sensitive or encrypted if the provider offers that.
3. **Redeploy.** Environment changes only take effect on a new deployment.
4. Sign in as the System Administrator → People Management → the **Create account** button is shown.

Security properties (unchanged by 0012, re-checked):

* The key is read only in `src/lib/supabase/admin.ts` (server code). The production build was searched: no key
  variable name appears in `.next/static` (browser bundles).
* The privileged client exposes only `auth.admin`. It is used only after `requireAdmin()`. Role, approver and
  details are then written with the administrator's own session under RLS. If that fails, the new Auth account is
  deleted again.
* Error messages never include the key.

Without the key, create accounts in Supabase → Authentication → Users → Add user (Auto Confirm). They appear in
People Management as Employees. Then assign role and approver in the app.

**Not verified in this update:** no real key or deployment was available, so whether account creation works on
your deployment has not been checked. Status: *Configuration Required*.
