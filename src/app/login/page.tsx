import { redirect } from 'next/navigation'
import { createClient } from '@/lib/supabase/server'
import { getSupabaseConfig } from '@/lib/supabase/config'
import { goToLogin, readSignInProfile, signInFailure, signInMessage } from '@/lib/sign-in'
import { Icon } from '@/components/Icon'
import { Notice, one, type SP } from '@/components/ui'
import SubmitButton from '@/components/SubmitButton'

export const metadata = { title: 'Sign in' }

async function signIn(formData: FormData) {
  'use server'
  const email = String(formData.get('email') ?? '').trim()
  const password = String(formData.get('password') ?? '')
  if (!email || !password) goToLogin('required')
  if (!getSupabaseConfig()) goToLogin('configuration')

  const supabase = await createClient()
  const { data, error } = await supabase.auth.signInWithPassword({ email, password })
  if (error) goToLogin(signInFailure(error))
  if (!data.user || !data.session) goToLogin('unavailable')

  // A valid authentication session alone does not grant access: the app also requires an active profile with a current role.
  const access = await readSignInProfile(supabase, data.user.id)
  if (access.reason) {
    await supabase.auth.signOut({ scope: 'local' })
    goToLogin(access.reason)
  }
  redirect('/')
}

export default async function LoginPage({ searchParams }: { searchParams: SP }) {
  const sp = await searchParams
  const configured = Boolean(getSupabaseConfig())
  const error = signInMessage(configured ? one(sp.reason) : 'configuration')
  return (
    <main className="login">
      <div className="login-layout">
        <div className="login-brand">
          <span className="logo"><Icon name="logo" size={24} /></span>
          <p>Smart Time &amp; Leave</p>
        </div>
        <form className="login-form" action={signIn} aria-labelledby="signin-heading">
          <h1 id="signin-heading">Sign in</h1>
          <p className="muted login-intro">Sign in with your work account.</p>
          {error && <Notice kind="bad">{error}</Notice>}
          <div className="fld">
            <label htmlFor="email">Email</label>
            <input id="email" name="email" type="email" autoComplete="email" required autoFocus />
          </div>
          <div className="fld">
            <label htmlFor="password">Password</label>
            <input id="password" name="password" type="password" autoComplete="current-password" required />
          </div>
          <SubmitButton className="btn primary login-btn" pendingLabel="Signing in…" disabled={!configured}>Sign in</SubmitButton>
          <p className="hint-line login-help">No account? Ask your System Administrator to create one.</p>
        </form>
      </div>
    </main>
  )
}
