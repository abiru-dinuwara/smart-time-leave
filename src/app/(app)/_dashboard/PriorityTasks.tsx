import Link from 'next/link'
import { Icon } from '@/components/Icon'
import { ADD_TIME, REQUEST_LEAVE, SUGGESTIONS, priorityTasks, showPersonalShortcuts } from '@/lib/priority-tasks'
import type { AppRole } from '@/lib/types'
import type { ApprovalCounts } from '@/lib/auth'

/** The few actions people perform most, immediately visible, even while dashboard data loads. */
export default function PriorityTasks({ role, tracksTime, counts }: { role: AppRole; tracksTime: boolean; counts?: ApprovalCounts }) {
  return (
    <section className="priority-workspace" aria-label="Your main tasks">
      <div className="priority-grid">
        {priorityTasks(role, tracksTime, counts).map((task) => <article className="priority-task" key={task.title}>
          <div className="priority-task-top">
            <span className="priority-icon"><Icon name={task.icon} size={23} /></span>
            <h2>{task.title}</h2>
            {task.badge && <span className="priority-waiting">{task.badge}</span>}
          </div>
          <p className="muted sm">{task.description}</p>
          <Link className="btn primary priority-cta" href={task.action.href}>{task.action.label}<Icon name="right" size={16}/></Link>
          {task.secondary && <div className="priority-secondary">
            {task.secondary.map(link => <Link key={link.href} href={link.href}>{link.label}</Link>)}
          </div>}
        </article>)}
      </div>
      {showPersonalShortcuts(role) && <div className="personal-shortcuts" aria-label="My own work">
        <span>My own work</span>
        {tracksTime && <><Link className="btn s" href={SUGGESTIONS}><Icon name="clock" size={16}/> Review suggestions</Link><Link className="btn s" href={ADD_TIME}>Log time manually</Link></>}
        <Link className="btn s" href={REQUEST_LEAVE}><Icon name="leave" size={16}/> Request leave</Link>
      </div>}
    </section>
  )
}
