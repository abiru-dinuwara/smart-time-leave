import { requireRole } from '@/lib/auth'
import { PROJECT_DETAIL_ROLES } from '@/lib/permissions'
import type { SP } from '@/components/ui'
import ProjectDetail from './ProjectDetail'

export const metadata = { title: 'Project workspace' }

export default async function ProjectDetailPage({ params, searchParams }: { params: Promise<{ id: string }>; searchParams: SP }) {
  // Direct links must enforce the same role restrictions as the navigation menu.
  const ctx = await requireRole(...PROJECT_DETAIL_ROLES)
  const { id } = await params
  return <ProjectDetail ctx={ctx} id={id} sp={await searchParams}/>
}
