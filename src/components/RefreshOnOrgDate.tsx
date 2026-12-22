'use client'

import { useRouter } from 'next/navigation'
import { useEffect } from 'react'
import { todayIn } from '@/lib/shared/dates'

export default function RefreshOnOrgDate({ today, timezone }: { today: string; timezone: string }) {
  const router = useRouter()
  useEffect(() => {
    let refreshed = false
    const checkDate = () => {
      if (!refreshed && todayIn(timezone) !== today) {
        refreshed = true
        router.refresh()
      }
    }
    checkDate()
    const timer = setInterval(checkDate, 30_000)
    document.addEventListener('visibilitychange', checkDate)
    return () => {
      clearInterval(timer)
      document.removeEventListener('visibilitychange', checkDate)
    }
  }, [router, timezone, today])
  return null
}
