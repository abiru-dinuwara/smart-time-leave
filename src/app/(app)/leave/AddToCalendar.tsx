import { googleCalendarLink, leaveEventTitle, outlookCalendarLink } from '@/lib/calendar/events'
import { LEAVE_LABEL, type LeaveType } from '@/lib/shared/types'

/** Three small links under approved leave: put the out-of-office day(s) in your own calendar. */
export default function AddToCalendar({ leave }: { leave: { id: string; type: LeaveType; start_date: string; end_date: string; half: 'none' | 'AM' | 'PM' } }) {
  const ev = {
    uid: leave.id,
    title: leaveEventTitle(LEAVE_LABEL[leave.type], leave.half),
    start: leave.start_date,
    end: leave.end_date,
  }
  return (
    <div className="xs add-cal">
      <span className="muted">Add to calendar:</span>{' '}
      <a href={googleCalendarLink(ev)} target="_blank" rel="noopener noreferrer">Google</a>{' · '}
      <a href={outlookCalendarLink(ev)} target="_blank" rel="noopener noreferrer">Outlook</a>{' · '}
      <a href={`/exports/leave-event?id=${leave.id}`}>.ics file</a>
    </div>
  )
}
