import Link from 'next/link'
import { cloneElement, isValidElement, useId, type ReactNode } from 'react'
import { Icon } from './Icon'
import type { Tone } from '@/lib/types'

const AVATAR_TONES = ['blue', 'teal', 'violet', 'amber', 'cyan', 'rose', 'slate']

export function Avatar({ name, large }: { name: string; large?: boolean }) {
  const initials = name.split(' ').map((x) => x[0]).join('').slice(0, 2).toUpperCase()
  let h = 0
  for (const ch of name) h = (h * 31 + ch.charCodeAt(0)) >>> 0
  return (
    <span className={`av av-${AVATAR_TONES[h % AVATAR_TONES.length]}${large ? ' l' : ''}`} aria-hidden="true">
      {initials}
    </span>
  )
}

/** Person with avatar, name and a secondary line. */
export function Person({ name, sub }: { name: string; sub?: ReactNode }) {
  return (
    <span className="person">
      <Avatar name={name} />
      <span className="grow">
        <span className="pn">{name}</span>
        {sub && <span className="muted xs">{sub}</span>}
      </span>
    </span>
  )
}

const TONE_ICON: Record<Tone, string> = { green: 'tick', red: 'xmark', amber: 'hourglass', blue: 'undo', gray: 'dash' }

/**
 * Status badge. Always shows a text label and a shape icon, so status is never
 * communicated by colour alone.
 */
export function Badge({ label, tone, icon = true }: { label: string; tone: Tone | string; icon?: boolean }) {
  const t = (tone in TONE_ICON ? tone : 'gray') as Tone
  return (
    <span className={`badge b-${t}`}>
      {icon && <Icon name={TONE_ICON[t]} size={12} />}
      {label}
    </span>
  )
}

/** Small neutral tag (roles, project codes, routes). */
export function Tag({ children, tone }: { children: ReactNode; tone?: 'primary' }) {
  return <span className={`tag${tone ? ` tag-${tone}` : ''}`}>{children}</span>
}

export function PageHead({ title, sub, children, className }: { title: string; sub?: ReactNode; children?: ReactNode; className?: string }) {
  return (
    <header className={`phead${className ? ` ${className}` : ''}`}>
      <div className="grow">
        <h1>{title}</h1>
        {sub && <p>{sub}</p>}
      </div>
      {children && <div className="pact">{children}</div>}
    </header>
  )
}

export function Stat({
  label,
  value,
  sub,
  tone,
  icon,
  href,
}: {
  label: string
  value: ReactNode
  sub?: ReactNode
  tone?: 'warn' | 'bad' | 'ok'
  icon?: string
  href?: string
}) {
  const body = (
    <>
      <div className="stat-top">
        <span className="l">{label}</span>
        {icon && <span className="stat-ic" data-icon={icon}><Icon name={icon} size={16} /></span>}
      </div>
      <div className="v">
        {value}
        {href && <Icon name="right" size={16} />}
      </div>
      {sub && <div className="s">{sub}</div>}
    </>
  )
  return href ? (
    <Link href={href} className={`stat link ${tone ?? ''}`}>{body}</Link>
  ) : (
    <div className={`stat ${tone ?? ''}`}>{body}</div>
  )
}

export function Notice({ kind = 'info', children, title }: { kind?: 'info' | 'warn' | 'bad' | 'ok'; children: ReactNode; title?: string }) {
  const icon = { info: 'info', warn: 'alert', bad: 'alert', ok: 'tick' }[kind]
  return (
    <div className={`notice n-${kind}`} role={kind === 'bad' ? 'alert' : kind === 'ok' ? 'status' : undefined}>
      <Icon name={icon} size={18} />
      <div className="grow">
        {title && <b className="nt">{title}</b>}
        {children}
      </div>
    </div>
  )
}

/** Shows the ?ok= / ?error= message that server actions redirect with. */
export function Flash({ ok, error }: { ok?: string; error?: string }) {
  return (
    <>
      {ok && <Notice kind="ok">{ok}</Notice>}
      {error && <Notice kind="bad">{error}</Notice>}
    </>
  )
}

export function Empty({ title, children, icon = 'inbox' }: { title: string; children?: ReactNode; icon?: string }) {
  return (
    <div className="empty">
      <span className="empty-ic"><Icon name={icon} size={22} /></span>
      <b>{title}</b>
      {children && <div>{children}</div>}
    </div>
  )
}

export function Bar({ value, tone, label }: { value: number; tone?: 'g' | 'r' | 'a'; label?: string }) {
  const pct = Math.round(Math.max(0, Math.min(1, value)) * 100)
  return (
    <div className={`bar ${tone ?? ''}`} role="progressbar" aria-valuenow={pct} aria-valuemin={0} aria-valuemax={100} aria-label={label}>
      <i style={{ width: `${pct}%` }} />
    </div>
  )
}

/** Visual daily progress; unavailable targets never look like zero progress. */
export function ProgressRing({ value, label }: { value: number | null; label: string }) {
  const pct = value !== null && Number.isFinite(value) ? Math.round(Math.max(0, Math.min(1, value)) * 100) : null
  return (
    <div className="progress-ring" style={{ backgroundImage: `conic-gradient(var(--primary) ${pct ?? 0}%, var(--primary-soft) 0)` }}
      role={pct === null ? 'img' : 'progressbar'} aria-label={pct === null ? `${label}: no target available` : label} aria-valuenow={pct ?? undefined} aria-valuemin={pct === null ? undefined : 0} aria-valuemax={pct === null ? undefined : 100}>
      <div className="progress-ring-center"><strong>{pct === null ? '—' : `${pct}%`}</strong><span>{pct === null ? 'No target' : 'Daily target'}</span></div>
    </div>
  )
}

export function Card({ title, action, children, flush, className }: { title?: ReactNode; action?: ReactNode; children: ReactNode; flush?: boolean; className?: string }) {
  return (
    <section className={`card${flush ? ' flush' : ''}${className ? ` ${className}` : ''}`}>
      {(title || action) && (
        <div className="ch">
          {typeof title === 'string' ? <h2>{title}</h2> : title}
          {action}
        </div>
      )}
      {children}
    </section>
  )
}

export function Tabs({ items, current }: { items: { key: string; label: string; href: string; count?: number }[]; current: string }) {
  return (
    <nav className="tabs" aria-label="Sections">
      {items.map((t) => (
        <Link key={t.key} href={t.href} className={t.key === current ? 'on' : ''} aria-current={t.key === current ? 'page' : undefined}>
          {t.label}
          {t.count !== undefined && <span className="c">{t.count}</span>}
        </Link>
      ))}
    </nav>
  )
}

export function TableScroll({ label, children, bordered }: { label: string; children: ReactNode; bordered?: boolean }) {
  return (
    <div className={`tw${bordered ? ' bordered' : ''}`} tabIndex={0} role="region" aria-label={label}>
      {children}
    </div>
  )
}

/** Server-rendered pagination. `hrefFor(page)` builds each link so all filters are kept. */
export function Pager({ page, pageSize, total, hrefFor }: { page: number; pageSize: number; total: number; hrefFor: (p: number) => string }) {
  const pages = Math.max(1, Math.ceil(total / pageSize))
  if (total === 0) return null
  const from = (page - 1) * pageSize + 1
  const to = Math.min(total, page * pageSize)
  return (
    <nav className="pager" aria-label="Pagination">
      <span className="muted sm">
        {from}–{to} of {total}
      </span>
      <div className="row">
        {page > 1 ? (
          <Link className="btn s" href={hrefFor(page - 1)} rel="prev"><Icon name="left" size={14} /> Previous</Link>
        ) : (
          <span className="btn s" aria-disabled="true"><Icon name="left" size={14} /> Previous</span>
        )}
        <span className="sm">Page {Math.min(page, pages)} of {pages}</span>
        {page < pages ? (
          <Link className="btn s" href={hrefFor(page + 1)} rel="next">Next <Icon name="right" size={14} /></Link>
        ) : (
          <span className="btn s" aria-disabled="true">Next <Icon name="right" size={14} /></span>
        )}
      </div>
    </nav>
  )
}

export function Skeleton({ lines = 3, height }: { lines?: number; height?: number }) {
  return (
    <div className="skel" aria-hidden="true">
      {Array.from({ length: lines }, (_, i) => (
        <i key={i} style={{ height: height ?? 12, width: `${90 - ((i * 17) % 40)}%` }} />
      ))}
    </div>
  )
}

export function CardSkeleton({ title }: { title?: string }) {
  return (
    <section className="card" aria-busy="true">
      {title && <div className="ch"><h2>{title}</h2></div>}
      <Skeleton lines={4} />
      <span className="sr">Loading…</span>
    </section>
  )
}

type FieldControlProps = { id?: string; 'aria-describedby'?: string; 'aria-invalid'?: boolean | 'true' | 'false' | 'grammar' | 'spelling' }

export function Field({
  label,
  hint,
  error,
  required,
  htmlFor,
  children,
}: {
  label: string
  hint?: string
  error?: string
  required?: boolean
  htmlFor?: string
  children: ReactNode
}) {
  const id = useId()
  const detailId = error || hint ? `${id}-detail` : undefined
  const control = isValidElement<FieldControlProps>(children) ? children : null
  const fieldId = htmlFor ?? control?.props.id ?? id
  const describedBy = [control?.props['aria-describedby'], detailId].filter(Boolean).join(' ')
  return (
    <div className={`fld${error ? ' has-err' : ''}`}>
      <label htmlFor={fieldId}>
        {label}
        {required && <span className="req" aria-hidden="true"> *</span>}
        {required && <span className="sr"> (required)</span>}
      </label>
      {control ? cloneElement(control, {
        id: fieldId,
        'aria-describedby': describedBy || undefined,
        'aria-invalid': error ? true : control.props['aria-invalid'],
      }) : children}
      {error ? (
        <span id={detailId} className="ferr" role="alert"><Icon name="alert" size={13} /> {error}</span>
      ) : (
        hint && <span id={detailId} className="hint">{hint}</span>
      )}
    </div>
  )
}

/** Key/value list used in approval and detail cards. */
export function KV({ items }: { items: [string, ReactNode][] }) {
  return (
    <dl className="kv">
      {items.map(([k, v]) => (
        <div key={k}>
          <dt>{k}</dt>
          <dd>{v}</dd>
        </div>
      ))}
    </dl>
  )
}

export type SP = Promise<Record<string, string | string[] | undefined>>
export const one = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v)
