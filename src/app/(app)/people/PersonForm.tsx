'use client'

import { useState, type ChangeEvent } from 'react'
import { Field, Notice } from '@/components/ui'
import SubmitButton from '@/components/SubmitButton'
import { APP_ROLES, ROLE_LONG_LABEL, ROUTE_LABEL, routeForRole, type AppRole, type Profile } from '@/lib/shared/types'
import type { AccountImpact } from './shared'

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
  action,
  returnTo,
}: {
  mode: 'create' | 'edit'
  person?: Profile
  /** Active people who can be assigned as an approver (Managers, CHROs, CEOs). */
  approvers: ApproverOption[]
  /** For edits: what changing or deactivating this account affects (update 0011). */
  impact?: AccountImpact
  action: (fd: FormData) => void | Promise<void>
  returnTo: string
}) {
  const [role, setRole] = useState<AppRole>(person?.role ?? 'employee')
  const [managerId, setManagerId] = useState(person?.manager_id ?? '')
  const [active, setActive] = useState(person?.active ?? true)
  const [showPassword, setShowPassword] = useState(false)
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

  const changesDuty = Boolean(person && (role !== person.role || !active))
  const losesApproverDuty = Boolean(impact && impact.reports > 0 && changesDuty)
  const losesProjects = Boolean(impact && impact.projects > 0 && changesDuty)
  const exempt = route === null
  // ADM-06: when an account joins the personal workflow from CEO / System Administrator
  // (or is new), time tracking must be chosen explicitly — never assumed.
  const wasExempt = person ? routeForRole(person.role) === null : true
  const trackDefault = person && !wasExempt ? (person.tracks_time ? 'yes' : 'no') : undefined

  return (
    <form action={action}>
      <input type="hidden" name="return_to" value={returnTo} />
      {person && <input type="hidden" name="id" value={person.id} />}
      <div className="frow">
        <Field label="Full name" required htmlFor={`pn-${uid}`}>
          <input id={`pn-${uid}`} name="full_name" defaultValue={person?.full_name ?? ''} required />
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
          <div className="fld">
            <label htmlFor={`pp-${uid}`}>Initial password<span className="req" aria-hidden="true"> *</span><span className="sr"> (required)</span></label>
            <div className="row tight">
              <input id={`pp-${uid}`} type={showPassword ? 'text' : 'password'} name="password" minLength={12} maxLength={128} required autoComplete="new-password" aria-describedby={`pp-${uid}-hint`} spellCheck={false} />
              <button type="button" className="btn s ghost" onClick={() => setShowPassword((v) => !v)} aria-controls={`pp-${uid}`} aria-pressed={showPassword}>
                {showPassword ? 'Hide' : 'Show'}
              </button>
            </div>
            <span className="hint" id={`pp-${uid}-hint`}>12–128 characters. Supabase may also apply its own password rules. Share it securely; the app does not store it.</span>
          </div>
        )}
      </div>
      <div className="frow">
        <Field label="Employee number" htmlFor={`pno-${uid}`}><input id={`pno-${uid}`} name="emp_no" defaultValue={person?.emp_no ?? ''} /></Field>
        <Field label="Position" htmlFor={`ppos-${uid}`}><input id={`ppos-${uid}`} name="position" defaultValue={person?.position ?? ''} /></Field>
        <Field label="Department" htmlFor={`pd-${uid}`}><input id={`pd-${uid}`} name="department" defaultValue={person?.department ?? ''} /></Field>
        <Field label="Team" htmlFor={`pt-${uid}`}><input id={`pt-${uid}`} name="team" defaultValue={person?.team ?? ''} /></Field>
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
      {route && options.length === 0 && (
        <Notice kind="warn">There is no active {ROUTE_LABEL[route]} yet. Create or assign one first, otherwise this person cannot submit requests.</Notice>
      )}
      <div className="row" style={{ marginBottom: 12, gap: 20, flexWrap: 'wrap' }}>
        {exempt ? (
          <span className="muted sm">Time tracking is always off for the {ROLE_LONG_LABEL[role]}.</span>
        ) : (
          <fieldset className="choice" style={{ border: 0, padding: 0, margin: 0 }}>
            <legend className="sm" style={{ fontWeight: 600 }}>Tracks time? <span className="req" aria-hidden="true">*</span><span className="sr"> (required)</span></legend>
            <label className="check"><input type="radio" name="tracks_time" value="yes" defaultChecked={trackDefault === 'yes'} required /> Yes — keeps a daily timesheet</label>
            <label className="check"><input type="radio" name="tracks_time" value="no" defaultChecked={trackDefault === 'no'} /> No — leave only</label>
          </fieldset>
        )}
        <label className="row"><input type="checkbox" name="active" checked={active} onChange={(e: ChangeEvent<HTMLInputElement>) => setActive(e.target.checked)} /> Active (can sign in)</label>
      </div>
      {losesApproverDuty && impact && (
        <Notice kind="warn" title="This person is an assigned approver">
          {impact.reports} active {impact.reports === 1 ? 'person reports' : 'people report'} to them
          {impact.pending > 0 ? `, with ${impact.pending} request${impact.pending === 1 ? '' : 's'} waiting for a decision` : ''}
          {impact.cancellations > 0 ? `, ${impact.cancellations} leave cancellation${impact.cancellations === 1 ? '' : 's'}` : ''}
          {impact.conflicts > 0 ? ` and ${impact.conflicts} open work/leave conflict${impact.conflicts === 1 ? '' : 's'}` : ''}. After this change
          they will have no valid approver until you reassign them on the Reporting Hierarchy page. Their waiting requests are kept and move to the new approver automatically.
        </Notice>
      )}
      {losesProjects && impact && (
        <Notice kind="warn" title="This person manages projects">
          They are the Project Manager of {impact.projects} active project{impact.projects === 1 ? '' : 's'}. The projects keep them as Project Manager until someone else is assigned; nothing is transferred automatically.
        </Notice>
      )}
      {(losesApproverDuty || losesProjects) && (
        <label className="check sm" style={{ marginBottom: 12 }}><input type="checkbox" name="confirm_impact" /> I have read the effect of this change and want to apply it.</label>
      )}
      {mode === 'edit' && exempt && person && routeForRole(person.role) !== null && (
        <Notice kind="info">Changing to {ROLE_LONG_LABEL[role]} removes the personal timesheet and leave. It is refused while this person still has unresolved requests; past records are kept.</Notice>
      )}
      <SubmitButton pendingLabel={mode === 'create' ? 'Creating…' : 'Saving…'}>{mode === 'create' ? 'Create account' : 'Save changes'}</SubmitButton>
    </form>
  )
}
