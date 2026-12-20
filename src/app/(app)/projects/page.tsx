import { requireRole } from '@/lib/auth'
import type { SP } from '@/components/ui'
import ProjectsView from './ProjectsView'

export const metadata = { title: 'Projects' }

export default async function Page({searchParams}:{searchParams:SP}) {
  const ctx=await requireRole('pm', 'hr', 'chro', 'ceo')
  return <ProjectsView ctx={ctx} sp={await searchParams}/>
}
