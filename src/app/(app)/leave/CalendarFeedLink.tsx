'use client'

import { useEffect, useRef, useState } from 'react'
import { Icon } from '@/components/Icon'
import { copyCalendarLink } from '@/lib/calendar/clipboard'

/** Only this small interactive control needs a browser; the feed card stays server-rendered. */
export default function CalendarFeedLink({ url }: { url: string }) {
  const input = useRef<HTMLInputElement>(null)
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null)
  const [status, setStatus] = useState<'idle' | 'copying' | 'copied' | 'manual'>('idle')

  useEffect(() => () => {
    if (timer.current !== null) clearTimeout(timer.current)
  }, [])

  async function copy() {
    if (timer.current !== null) clearTimeout(timer.current)
    setStatus('copying')
    const ok = await copyCalendarLink(url, navigator.clipboard)
    if (ok) {
      setStatus('copied')
      timer.current = setTimeout(() => setStatus('idle'), 2000)
    } else {
      // Clipboard permissions may be unavailable. Select the exact link for manual copying.
      input.current?.focus()
      input.current?.select()
      setStatus('manual')
    }
  }

  return (
    <div className="fld feed-link">
      <label htmlFor="feed-url">Your private calendar link</label>
      <div className="feed-link-row">
        <input id="feed-url" ref={input} type="url" readOnly value={url} aria-describedby="feed-help feed-copy-status" />
        <button type="button" className={`btn ${status === 'copied' ? 'success' : 'primary'} feed-copy-btn`}
          onClick={copy} disabled={status === 'copying'}>
          <Icon name={status === 'copied' ? 'tick' : 'copy'} size={17} />
          {status === 'copied' ? 'Copied!' : status === 'copying' ? 'Copying…' : 'Copy link'}
        </button>
      </div>
      <span id="feed-copy-status" role="status" className={status === 'manual' ? 'hint' : 'sr-only'}>
        {status === 'copied' ? 'Calendar link copied to clipboard.' : status === 'manual' ? 'Automatic copying was unavailable. The link is selected; copy it using your device’s Copy command.' : ''}
      </span>
    </div>
  )
}
