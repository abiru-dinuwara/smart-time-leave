'use client'

import Link from 'next/link'
import { usePathname } from 'next/navigation'
import { useEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type ReactNode } from 'react'
import { Icon } from './Icon'
import type { NavGroup, NavItem } from '@/lib/nav'

interface Props {
  nav: NavGroup[]
  counts: { approvals: number; notifications: number }
  orgName: string
  userName: string
  userEmail: string
  roleLabel: string
  children: ReactNode
}

export default function AppShell({ nav, counts, orgName, userName, userEmail, roleLabel, children }: Props) {
  const pathname = usePathname()
  const [collapsed, setCollapsed] = useState(false)
  const [drawer, setDrawer] = useState(false)
  const [menu, setMenu] = useState(false)
  const menuRef = useRef<HTMLDivElement>(null)
  const profileButton = useRef<HTMLButtonElement>(null)
  const drawerButton = useRef<HTMLButtonElement>(null)
  const closeButton = useRef<HTMLButtonElement>(null)

  useEffect(() => {
    setDrawer(false)
    setMenu(false)
  }, [pathname])

  useEffect(() => {
    // Close the mobile drawer when the viewport becomes desktop-sized so it cannot remain modal.
    const desktop = window.matchMedia('(min-width: 861px)')
    function hideDrawer() {
      if (desktop.matches) setDrawer(false)
    }
    desktop.addEventListener('change', hideDrawer)
    return () => desktop.removeEventListener('change', hideDrawer)
  }, [])

  useEffect(() => {
    if (drawer) closeButton.current?.focus()
  }, [drawer])

  function closeDrawer() {
    setDrawer(false)
    // The opener becomes focusable again when the workspace loses inert.
    requestAnimationFrame(() => drawerButton.current?.focus())
  }

  // Keep keyboard focus inside the open mobile drawer until the user closes it.
  function keepDrawerFocus(event: ReactKeyboardEvent<HTMLElement>) {
    if (!drawer || event.key !== 'Tab') return
    const first = closeButton.current
    const last = Array.from(event.currentTarget.querySelectorAll<HTMLElement>('.nav a, .nav-btn')).at(-1)
    if (event.shiftKey && event.target === first && last) {
      event.preventDefault()
      last.focus()
    } else if (!event.shiftKey && event.target === last) {
      event.preventDefault()
      first?.focus()
    }
  }

  useEffect(() => {
    function onKey(e: KeyboardEvent) {
      if (e.key !== 'Escape') return
      if (drawer) {
        closeDrawer()
      } else if (menu) {
        setMenu(false)
        profileButton.current?.focus()
      }
    }
    function onClick(e: PointerEvent) {
      if (menuRef.current && !menuRef.current.contains(e.target as Node)) setMenu(false)
    }
    document.addEventListener('keydown', onKey)
    document.addEventListener('pointerdown', onClick)
    return () => {
      document.removeEventListener('keydown', onKey)
      document.removeEventListener('pointerdown', onClick)
    }
  }, [drawer, menu])

  // The most specific matching item is active (/approvals/history beats /approvals).
  const all = nav.flatMap((g) => g.items).filter((n) => !n.action)
  const matches = (href: string) => (href === '/' ? pathname === '/' : pathname === href || pathname.startsWith(href + '/'))
  const active = all.filter((n) => matches(n.href)).sort((a, b) => b.href.length - a.href.length)[0]
  const badge = (n: NavItem) => (n.badge ? counts[n.badge] : 0)

  return (
    <div className={`shell${collapsed ? ' collapsed' : ''}${drawer ? ' drawer-open' : ''}`}>
      <a href="#main" className="skip" tabIndex={drawer ? -1 : undefined}>Skip to main content</a>
        <header className="top" inert={drawer || undefined}>
          <button type="button" className="icon-btn hamb" ref={drawerButton} onClick={() => setDrawer(true)} aria-label="Open menu" aria-expanded={drawer} aria-controls="workspace-navigation">
            <Icon name="menu" />
          </button>
          <button type="button" className="icon-btn desktop-collapse" onClick={() => setCollapsed(c => !c)} aria-label={collapsed ? 'Expand menu' : 'Collapse menu'} aria-expanded={!collapsed} aria-controls="workspace-navigation" title={collapsed ? 'Expand sidebar' : 'Collapse sidebar'}>
            <Icon name="panel" />
          </button>
          <div className="top-brand">
            <span className="logo"><Icon name="logo" size={18} /></span>
            <span className="top-brand-name"><b>Smart Time &amp; Leave</b><span>{orgName}</span></span>
          </div>
          <div className="sp" />
          <Link href="/notifications" className="icon-btn" aria-label={`Notifications${counts.notifications ? `, ${counts.notifications} unread` : ''}`}>
            <Icon name="bell" />
            {counts.notifications > 0 && <span className="dot" aria-hidden="true">{counts.notifications > 99 ? '99+' : counts.notifications}</span>}
          </Link>
          <div
            className="profile"
            ref={menuRef}
            onBlur={(e) => {
              if (e.relatedTarget && !e.currentTarget.contains(e.relatedTarget)) setMenu(false)
            }}
          >
            <button type="button" className="pbtn" ref={profileButton} onClick={() => setMenu((m) => !m)} aria-label={`${userName} ${roleLabel}, account options`} aria-expanded={menu} aria-controls="account-details">
              <span className="account-icon" aria-hidden="true">{userName.trim().split(/\s+/).filter(Boolean).slice(0,2).map(n=>n[0]).join('').toUpperCase() || <Icon name="user" size={17}/>}</span>
              <span className="pmeta">
                <span className="pname">{userName}</span>
                {' '}
                <span className="prole">{roleLabel}</span>
              </span>
              <Icon name="right" size={14} />
            </button>
            <div className="menu" id="account-details" hidden={!menu}>
              <div className="menu-head">
                <b>{userName}</b>
                <div className="muted xs">{userEmail}</div>
                <div className="muted xs">{roleLabel}</div>
              </div>
              <hr />
              <Link href="/profile" className="menu-link"><Icon name="idcard" /> My profile</Link>
              <form action="/auth/signout" method="post" className="signout">
                <button type="submit"><Icon name="lock" /> Sign out</button>
              </form>
            </div>
          </div>
        </header>
      <aside
        id="workspace-navigation"
        className="side"
        aria-label="Main navigation"
        role={drawer ? 'dialog' : undefined}
        aria-modal={drawer || undefined}
        onKeyDown={keepDrawerFocus}
      >
        <div className="brand">
          <span className="logo"><Icon name="logo" size={18} /></span>
          <span className="lbl">
            <b>Smart Time &amp; Leave</b>
            <span>{orgName}</span>
          </span>
          <button type="button" className="icon-btn drawer-close" ref={closeButton} onClick={closeDrawer} aria-label="Close menu">
            <Icon name="xmark" />
          </button>
        </div>
        <div className="side-workspace lbl">
          <span className="side-workspace-icon"><Icon name="user" size={17} /></span>
          <div className="grow"><b>{roleLabel}</b><span>{orgName}</span></div>
        </div>
        <nav className="nav" aria-label="Workspace">
          {nav.filter(g => g.items.length > 0).map((g) => (
            <div className="nav-group" key={g.label}>
              <div className="nav-h lbl">{g.label}</div>
              {g.items.map((n) => {
                if (n.action === 'signout') {
                  return (
                    <form key={n.href} action={n.href} method="post" className="nav-form">
                      <button type="submit" className="nav-btn" title={n.label} aria-label={n.label}>
                        <Icon name={n.icon} />
                        <span className="lbl">{n.label}</span>
                      </button>
                    </form>
                  )
                }
                const on = active?.href === n.href
                const b = badge(n)
                const displayedCount = b > 99 ? '99+' : b
                const countLabel = n.badge === 'notifications' ? 'unread' : 'pending'
                return (
                  <Link
                    key={n.href}
                    href={n.href}
                    className={on ? 'active' : ''}
                    title={n.label}
                    aria-label={b ? `${n.label} ${displayedCount} ${countLabel}${b > 99 ? `, ${b} total` : ''}` : n.label}
                    aria-current={on ? 'page' : undefined}
                    onClick={drawer ? closeDrawer : undefined}
                  >
                    <Icon name={n.icon} />
                    <span className="lbl">{n.label}</span>
                    {b > 0 && (
                      <> <span className="cnt" aria-hidden="true">{displayedCount}</span></>
                    )}
                  </Link>
                )
              })}
            </div>
          ))}
        </nav>

      </aside>
      <div className="overlay" onClick={closeDrawer} aria-hidden="true" />
      <div className="mainwrap" inert={drawer || undefined}>

        <main id="main" tabIndex={-1}>
          <div className="crumbs">
            <span>{roleLabel}</span>
            {active && <><Icon name="right" size={14} /><b>{active.label}</b></>}
          </div>
          {children}
        </main>
      </div>
    </div>
  )
}
