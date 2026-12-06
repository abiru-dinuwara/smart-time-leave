'use client'

import { useState } from 'react'

/**
 * Days-per-year box + "No annual limit" box for one leave type (BUG-003, update 0012).
 * Ticking "No annual limit" disables the number (a disabled input is not sent), so a
 * stale number left in the box can no longer make the save fail with "not both".
 * Unticking it brings the box back. Without JavaScript the server still asks for one
 * explicit choice, exactly as before.
 */
export default function PolicyAllowance({ type, label, days, unlimited }: { type: string; label: string; days: number | null; unlimited: boolean }) {
  const [noLimit, setNoLimit] = useState(unlimited)
  const id = `pd-${type}`
  const hintId = `${id}-hint`
  return (
    <>
      <div className="fld">
        <label htmlFor={id}>{label}</label>
        <input
          id={id}
          type="number"
          step="0.5"
          min="0"
          max="365"
          name={`days_${type}`}
          defaultValue={days ?? ''}
          disabled={noLimit}
          aria-describedby={hintId}
        />
        <span className="hint" id={hintId}>{noLimit ? 'No annual limit — untick the box to enter days' : 'Days per year (whole or half days), or tick No annual limit'}</span>
      </div>
      <div className="fld">
        <label className="check"><input type="checkbox" name={`unlimited_${type}`} checked={noLimit} onChange={(e) => setNoLimit(e.target.checked)} /> No annual limit</label>
      </div>
    </>
  )
}
