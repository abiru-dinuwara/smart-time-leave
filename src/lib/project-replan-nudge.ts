import { after } from 'next/server'

/** After a successful authorised mutation. Database queue is durable; this is only a best-effort nudge. */
export function nudgeQueuedPlans() {
  after(async () => {
    try {
      const { processQueuedPlans } = await import('./project-replan-server')
      const result = await processQueuedPlans(3)
      if (result.error) console.warn('[project-plans] refresh deferred:', result.error)
    } catch { console.warn('[project-plans] refresh deferred to scheduled worker') }
  })
}
