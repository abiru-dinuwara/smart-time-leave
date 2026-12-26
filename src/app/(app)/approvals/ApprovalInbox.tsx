'use client'

import { useId, useRef, useState, type ReactNode } from 'react'
import { Icon } from '@/components/Icon'

type InboxItem = { id: string; label: string; summary: ReactNode; content: ReactNode }

/** The same server-rendered request details and revision-locked forms, with a selectable queue.
 * Keep panels mounted so switching requests does not discard an unfinished decision comment.
 */
export default function ApprovalInbox({ items }: { items: InboxItem[] }) {
  const prefix = useId()
  const [selectedId, setSelectedId] = useState(items[0]?.id)
  const detailRef = useRef<HTMLDivElement>(null)
  function selectRequest(id: string) {
    setSelectedId(id)
    if (window.matchMedia('(max-width: 1099px)').matches) {
      requestAnimationFrame(() => detailRef.current?.scrollIntoView({ block: 'start' }))
    }
  }
  const selected = items.some(item => item.id === selectedId) ? selectedId : items[0]?.id
  return (
    <div className="approval-inbox">
      <section className="card inbox-list">
        <div className="ch"><h2>Pending review</h2><span className="count-pill">{items.length}</span></div>
        <ul aria-label="Requests awaiting review">
          {items.map((item, index) => (
            <li key={item.id}>
              <button type="button" className={`inbox-item${item.id === selected ? ' selected' : ''}`}
                id={`${prefix}-request-${index}`} aria-pressed={item.id === selected}
                aria-label={item.label} aria-controls={`${prefix}-detail-${index}`} onClick={() => selectRequest(item.id)}>
                <span className="appr-heading">{item.summary}</span><Icon name="right" size={16} />
              </button>
            </li>
          ))}
        </ul>
      </section>
      <div className="inbox-detail" ref={detailRef}>
        {items.map((item, index) => (
          <section key={item.id} className="card inbox-panel" id={`${prefix}-detail-${index}`}
            aria-labelledby={`${prefix}-request-${index}`} hidden={item.id !== selected}>
            <div className="ch"><h2>Request details</h2></div>
            <div className="inbox-detail-summary"><div className="appr-heading">{item.summary}</div></div>
            <div className="appr-body">{item.content}</div>
          </section>
        ))}
      </div>
    </div>
  )
}
