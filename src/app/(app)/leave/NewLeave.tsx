'use client'

import { useState } from 'react'
import { Icon } from '@/components/Icon'
import type { ApproverInfo } from '@/lib/routing'
import type { LeaveDraft } from '@/lib/leave-assist/parse'
import LeaveAssistant from './LeaveAssistant'
import LeaveForm, { type LeaveFormValues } from './LeaveForm'

/**
 * New leave request = the optional assistant + the normal leave form.
 * "Use these dates" remounts the form pre-filled; the reason is left for the
 * employee to write, and submitting still goes through saveLeave + the database checks.
 */
export default function NewLeave({ today, approver }: { today: string; approver: Pick<ApproverInfo, 'sentence' | 'blocked'> }) {
  const [prefill, setPrefill] = useState<LeaveFormValues | undefined>(undefined)
  const [version, setVersion] = useState(0)
  const [manualOpen, setManualOpen] = useState(false)

  function use(d: LeaveDraft) {
    setPrefill({ type: d.type, start_date: d.start_date, end_date: d.end_date, half: d.half, reason: '' })
    setVersion((v) => v + 1)
    setManualOpen(true)
  }

  return (
    <>
      <div className="leave-assistant-option"><LeaveAssistant onUse={use} /></div>
      <details className="priority-disclosure" open={manualOpen} onToggle={e => setManualOpen(e.currentTarget.open)}>
        <summary><span><b>{prefill ? 'Review & submit your leave details' : 'Enter leave details manually'}</b><small>{prefill ? 'Check the dates, add a reason and submit' : 'Choose dates and leave type yourself'}</small></span><Icon name="right" size={16}/></summary>
        <div className="disclosure-content"><LeaveForm key={version} today={today} req={prefill} approver={approver} /></div>
      </details>
    </>
  )
}
