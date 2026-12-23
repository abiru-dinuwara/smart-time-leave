'use client'

import { useRouter } from 'next/navigation'
import { useEffect } from 'react'
import { todayIn } from '@/lib/dates'

export default function RefreshOnOrgDate({ today, timezone }: { today: string; timezone: string }) {
  const router = useRouter()
  useEffect(() => {
    let refreshed = false
    // Use the organisation date rather than the device date, and refresh once when it changes.
    const checkDate = () => {
      if (!refreshed && todayIn(timezone) !== today) {
        refreshed = true
        router.refresh()
      }
    }
    checkDate()
    // Check again after the tab becomes visible, in case it was asleep at midnight.
    const timer = setInterval(checkDate, 30_000)
    document.addEventListener('visibilitychange', checkDate)
    return () => {
      clearInterval(timer)
      document.removeEventListener('visibilitychange', checkDate)
    }
  }, [router, timezone, today])
  return null
}
