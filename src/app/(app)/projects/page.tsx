import { requireRole } from '@/lib/auth'
import { PROJECT_SUMMARY_ROLES } from '@/lib/permissions'
import type { SP } from '@/components/ui'
import ProjectsView from './ProjectsView'

export const metadata = { title: 'Projects' }

export default async function Page({searchParams}:{searchParams:SP}) {
  const ctx=await requireRole(...PROJECT_SUMMARY_ROLES)
  return <ProjectsView ctx={ctx} sp={await searchParams}/>
}
