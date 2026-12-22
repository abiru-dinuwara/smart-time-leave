'use client'

import { useState } from 'react'
import type { ApproverInfo } from '@/lib/access/routing'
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

  function use(d: LeaveDraft) {
    setPrefill({ type: d.type, start_date: d.start_date, end_date: d.end_date, half: d.half, reason: '' })
    setVersion((v) => v + 1)
  }

  return (
    <>
      <LeaveAssistant onUse={use} />
      <LeaveForm key={version} today={today} req={prefill} approver={approver} />
    </>
  )
}
