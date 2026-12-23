import { requireContext } from '@/lib/auth'
import type { SP } from '@/components/ui'
import CapacityView from './CapacityView'

export const metadata = { title: 'Capacity' }

export default async function Page({searchParams}:{searchParams:SP}) {
  // The view checks which capacity scopes are available to the signed-in role.
  const ctx=await requireContext()
  return <CapacityView ctx={ctx} sp={await searchParams}/>
}
