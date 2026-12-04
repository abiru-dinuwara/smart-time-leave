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
    <div className="login">
      <form className="card" action={signIn}>
        <span className="logo"><Icon name="logo" size={20} /></span>
        <h1>Smart Time &amp; Leave</h1>
        <p className="muted" style={{ marginBottom: 18 }}>Sign in with your work account.</p>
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
        <p className="hint-line" style={{ marginTop: 14 }}>No account? Ask your System Administrator to create one.</p>
      </form>
    </div>
  )
}
