'use client'

import { useState, type ChangeEvent } from 'react'
import { Field, Notice } from '@/components/ui'
import ConfirmButton from '@/components/ConfirmButton'
import SubmitButton from '@/components/SubmitButton'
import { APP_ROLES, ROLE_LONG_LABEL, ROUTE_LABEL, routeForRole, type AppRole, type Profile } from '@/lib/types'

export interface ApproverOption {
  id: string
  full_name: string
  role: AppRole
}

/**
 * Create / edit an account (System Administrator only). The approver list follows the
 * selected role immediately: Employee / Team Leader / PM → active Managers; Manager / HR →
 * active CHROs; CHRO → active CEOs; CEO and System Administrator → no approver. Display
 * only: guard_profile_update() and profiles_validate_hierarchy() in the database decide.
 */
export default function PersonForm({
  mode,
  person,
  approvers,
  impact,
  ownedProjects = [],
  action,
  returnTo,
}: {
  mode: 'create' | 'edit'
  person?: Profile
  /** Active people who can be assigned as an approver (Managers, CHROs, CEOs). */
  approvers: ApproverOption[]
  /** For edits: people who report to this person and their waiting requests. */
  impact?: { reports: number; pending: number }
  ownedProjects?: string[]
  action: (fd: FormData) => void | Promise<void>
  returnTo: string
}) {
  const [role, setRole] = useState<AppRole>(person?.role ?? 'employee')
  const [managerId, setManagerId] = useState(person?.manager_id ?? '')
  const [active, setActive] = useState(person?.active ?? true)
  const route = routeForRole(role)
  const options = route ? approvers.filter((a) => a.role === route && a.id !== person?.id) : []
  const uid = person?.id ?? 'new'

  function changeRole(e: ChangeEvent<HTMLSelectElement>) {
    const next = e.target.value as AppRole
    setRole(next)
    const nextRoute = routeForRole(next)
    // keep the chosen approver only if it is valid for the new role
    if (!nextRoute || !approvers.some((a) => a.id === managerId && a.role === nextRoute)) setManagerId('')
  }

  const losesApproverDuty = Boolean(impact && impact.reports > 0 && person && (role !== person.role || !active))
  const exempt = route === null
  const losesProjectDuty = person?.role === 'pm' && (role !== 'pm' || !active) && ownedProjects.length > 0
  const entersPersonalWorkflow = Boolean(person && routeForRole(person.role) === null && route !== null)

  return (
    <form action={action}>
      <input type="hidden" name="return_to" value={returnTo} />
      {person && <input type="hidden" name="id" value={person.id} />}
      <div className="frow">
        <Field label="Full name" required htmlFor={`pn-${uid}`}>
          <input id={`pn-${uid}`} name="full_name" defaultValue={person?.full_name ?? ''} maxLength={120} required />
        </Field>
        {mode === 'create' ? (
          <Field label="Email (sign-in)" required htmlFor={`pe-${uid}`}>
            <input id={`pe-${uid}`} type="email" name="email" maxLength={254} required autoComplete="off" />
          </Field>
        ) : (
          <Field label="Email (sign-in)" hint="Managed by Supabase Authentication">
            <input value={person?.email ?? ''} readOnly aria-readonly="true" />
          </Field>
        )}
        {mode === 'create' && (
          <Field label="Initial password" required hint="At least 12 characters. Share it securely; it is not stored by the app." htmlFor={`pp-${uid}`}>
            <input id={`pp-${uid}`} type="password" name="password" minLength={12} maxLength={128} required autoComplete="new-password" />
          </Field>
        )}
      </div>
      <div className="frow">
        <Field label="Employee number" htmlFor={`pno-${uid}`}><input id={`pno-${uid}`} name="emp_no" defaultValue={person?.emp_no ?? ''} maxLength={40} /></Field>
        <Field label="Position" htmlFor={`ppos-${uid}`}><input id={`ppos-${uid}`} name="position" defaultValue={person?.position ?? ''} maxLength={120} /></Field>
        <Field label="Department" htmlFor={`pd-${uid}`}><input id={`pd-${uid}`} name="department" defaultValue={person?.department ?? ''} maxLength={120} /></Field>
        <Field label="Team" htmlFor={`pt-${uid}`}><input id={`pt-${uid}`} name="team" defaultValue={person?.team ?? ''} maxLength={120} /></Field>
      </div>
      <div className="frow">
        <Field label="Application role" required hint="One of the eight fixed roles." htmlFor={`pr-${uid}`}>
          <select id={`pr-${uid}`} name="role" value={role} onChange={changeRole} required>
            {APP_ROLES.map((r) => <option key={r} value={r}>{ROLE_LONG_LABEL[r]}</option>)}
          </select>
        </Field>
        {route ? (
          <Field
            label={`Assigned ${ROUTE_LABEL[route]}`}
            hint={`Must be an active ${ROUTE_LABEL[route]}. Only this person approves their timesheets, leave and cancellations.`}
            htmlFor={`pm-${uid}`}
          >
            <select id={`pm-${uid}`} name="manager_id" value={managerId} onChange={(e: ChangeEvent<HTMLSelectElement>) => setManagerId(e.target.value)}>
              <option value="">— none (requests cannot be submitted) —</option>
              {options.map((m) => <option key={m.id} value={m.id}>{m.full_name}</option>)}
            </select>
          </Field>
        ) : (
          <Field label="Assigned approver" hint="This role has no approver and no personal timesheet or leave.">
            <input value="Not applicable" readOnly aria-readonly="true" />
          </Field>
        )}
      </div>
      {route && active && !managerId && (
        <Notice kind="warn">This account can be activated now. Assign an active {ROUTE_LABEL[route]} before this person can submit requests.</Notice>
      )}
      <div className="row" style={{ marginBottom: 12, gap: 20, flexWrap: 'wrap' }}>
        {exempt ? (
          <span className="muted sm">Time tracking is always off for the {ROLE_LONG_LABEL[role]}.</span>
        ) : (
          <Field label="Time tracking" hint={entersPersonalWorkflow ? 'Choose a tracking setting for this role.' : undefined}>
            <select key={entersPersonalWorkflow ? 'new-workflow' : 'existing-tracking'} name="tracks_time"
              defaultValue={entersPersonalWorkflow ? '' : (person?.tracks_time ?? true) ? 'on' : 'off'} required>
              <option value="" disabled>Choose…</option>
              <option value="on">Enabled</option>
              <option value="off">Disabled</option>
            </select>
          </Field>
        )}
        {mode === 'edit' && (
          <label className="row"><input type="checkbox" name="active" checked={active} onChange={(e: ChangeEvent<HTMLInputElement>) => setActive(e.target.checked)} /> Active (can sign in)</label>
        )}
      </div>
      {losesApproverDuty && impact && (
        <Notice kind="warn" title="This person is an assigned approver">
          {impact.reports} active {impact.reports === 1 ? 'person reports' : 'people report'} to them
          {impact.pending > 0 ? `, with ${impact.pending} request${impact.pending === 1 ? '' : 's'} waiting for a decision` : ''}. After this change
          they will have no valid approver until you reassign them on the Reporting Hierarchy page. Their waiting requests are kept and move to the new approver automatically.
        </Notice>
      )}
      {mode === 'edit' && exempt && person && routeForRole(person.role) !== null && (
        <Notice kind="info">Changing to {ROLE_LONG_LABEL[role]} removes the personal timesheet and leave. It is refused while this person still has unresolved requests; past records are kept.</Notice>
      )}
      {losesProjectDuty && <Notice kind="warn" title="Owned projects">
        {ownedProjects.join(', ')}. These projects keep their existing owner and history.
      </Notice>}
      {losesApproverDuty || losesProjectDuty ? (
        <ConfirmButton className="btn primary" title="Confirm account change"
          message="Review the affected reporting assignments and projects before saving."
          confirmLabel="Save account change">Save changes</ConfirmButton>
      ) : (
        <SubmitButton pendingLabel={mode === 'create' ? 'Creating…' : 'Saving…'}>{mode === 'create' ? 'Create account' : 'Save changes'}</SubmitButton>
      )}
    </form>
  )
}
