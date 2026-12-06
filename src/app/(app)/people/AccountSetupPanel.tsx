import { KEY_VARS, keyKindLabel, type AdminDiagnostics } from '@/lib/supabase/admin-config'
import SubmitButton from '@/components/SubmitButton'
import { testAccountCreationSetup } from './actions'

/**
 * Account-creation setup, as seen by THIS running deployment (System Administrator only,
 * update 0012). Shows variable names, key kinds and yes/no facts — never a key value —
 * so the deployment owner can see why creation is (not) available, and a live test
 * that asks Supabase Authentication whether it accepts the key.
 */
export default function AccountSetupPanel({ d, open }: { d: AdminDiagnostics; open?: boolean }) {
  const present = new Map(d.keys.map((k) => [k.name, k]))
  return (
    <details className="form" open={open} style={{ marginTop: 10 }}>
      <summary className="sm">Account-creation setup on this deployment</summary>
      <ul className="sm" style={{ margin: '8px 0', paddingLeft: 18 }}>
        <li>Environment: {d.deployment.vercelEnv ?? 'not Vercel / unknown'}{d.deployment.commit ? ` · deployment of commit ${d.deployment.commit}` : ''}{d.deployment.region ? ` · region ${d.deployment.region}` : ''}</li>
        {KEY_VARS.map((name) => {
          const k = present.get(name)
          return (
            <li key={name}>
              <code>{name}</code>: {k ? <>present — {keyKindLabel(k.kind)}{k.cleaned ? ' (quotes, "Bearer " or spaces were removed from the value)' : ''}{d.source === name ? ' — in use' : ''}</> : d.emptyVars.includes(name) ? 'present but EMPTY' : 'not present in this deployment'}
            </li>
          )
        })}
        <li>Supabase project (from NEXT_PUBLIC_SUPABASE_URL): {d.urlRef ?? 'custom domain / not detectable'}{d.serverUrlMismatch ? ' — SUPABASE_URL points to a DIFFERENT project' : ''}</li>
        {d.keys.some((k) => k.ref && d.urlRef && k.ref !== d.urlRef) && <li>The legacy key belongs to project {d.keys.find((k) => k.ref)?.ref}, not {d.urlRef}.</li>}
        {d.nearMisses.length > 0 && <li>Similar variable names found (not used): {d.nearMisses.map((n) => <code key={n} style={{ marginRight: 6 }}>{JSON.stringify(n)}</code>)}</li>}
        {d.publicExposure.length > 0 && <li><b>Security:</b> a privileged key is configured under a NEXT_PUBLIC_ name. Remove that variable, rotate the secret key in Supabase, and set it as SUPABASE_SERVICE_ROLE_KEY.</li>}
      </ul>
      <form action={testAccountCreationSetup}>
        <SubmitButton pendingLabel="Testing…">Test setup with Supabase</SubmitButton>
        <span className="muted xs" style={{ marginLeft: 8 }}>Reads one user id to confirm the key works. Changes nothing.</span>
      </form>
    </details>
  )
}
