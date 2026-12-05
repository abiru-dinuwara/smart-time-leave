'use client'

import { useState, type TextareaHTMLAttributes } from 'react'

/**
 * A textarea with a visible character count (update 0011).
 * It deliberately has NO maxLength: browsers silently cut pasted text at maxLength,
 * and silent truncation is not allowed. Over-long text stays in the box, the count
 * turns red, and the form's validation (and the database) refuses it with a message.
 */
export default function LimitedText({ max, defaultValue, id, 'aria-describedby': description, ...rest }: Omit<TextareaHTMLAttributes<HTMLTextAreaElement>, 'maxLength'> & { max: number; id: string; defaultValue?: string }) {
  const [len, setLen] = useState((defaultValue ?? '').length)
  const over = len > max
  const describedBy = [`${id}-count`, description].filter(Boolean).join(' ')
  return (
    <>
      <textarea id={id} defaultValue={defaultValue} aria-describedby={describedBy} {...rest} onInput={(e) => setLen(e.currentTarget.value.length)} />
      <span id={`${id}-count`} className={`xs ${over ? 'ferr' : 'muted'}`} aria-live={over ? 'polite' : 'off'}>
        {len.toLocaleString('en')} / {max.toLocaleString('en')} characters{over ? ` — ${(len - max).toLocaleString('en')} too many` : ''}
      </span>
    </>
  )
}
