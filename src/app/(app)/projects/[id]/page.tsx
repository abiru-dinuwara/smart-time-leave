import { requireRole } from '@/lib/auth'
import type { SP } from '@/components/ui'
import ProjectDetail from './ProjectDetail'

export const metadata = { title: 'Project workspace' }

export default async function ProjectDetailPage({ params, searchParams }: { params: Promise<{ id: string }>; searchParams: SP }) {
  const ctx = await requireRole('pm', 'hr', 'chro', 'ceo')
  const { id } = await params
  return <ProjectDetail ctx={ctx} id={id} sp={await searchParams}/>
}
