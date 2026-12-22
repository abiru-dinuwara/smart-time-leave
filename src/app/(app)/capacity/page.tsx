import { requireContext } from '@/lib/access/auth'
import type { SP } from '@/components/ui'
import CapacityView from './CapacityView'

export const metadata = { title: 'Capacity' }

export default async function Page({searchParams}:{searchParams:SP}) {
  const ctx=await requireContext()
  return <CapacityView ctx={ctx} sp={await searchParams}/>
}
