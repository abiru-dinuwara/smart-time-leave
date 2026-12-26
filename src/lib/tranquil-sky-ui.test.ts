import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { createElement } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import { ProgressRing } from '../components/ui'
import ApprovalInbox from '../app/(app)/approvals/ApprovalInbox'

test('Tranquil Sky uses the six confirmed palette colours', () => {
  const css = readFileSync('src/app/globals.css', 'utf8')
  for (const [token, expected] of Object.entries({
    primary: '#2E6687', text: '#20323F', 'side-bg': '#E8F3F8',
    'primary-soft': '#D6EAF5', bg: '#F7FAFC', surface: '#FFFFFF',
  })) {
    const matches = [...css.matchAll(new RegExp(`--${token}:\\s*([^;]+);`, 'g'))]
    assert.ok(matches.length, token)
    for (const match of matches) assert.equal(match[1].trim().toUpperCase(), expected)
  }
})

test('the daily ring shows completed work, clamps the visual percentage, and handles unavailable targets', () => {
  const render = (value: number | null) => renderToStaticMarkup(createElement(ProgressRing, { value, label: 'Daily progress' }))
  assert.match(render(.625), /aria-valuenow="63"/)
  assert.match(render(1.4), /aria-valuenow="100"/)
  assert.match(render(-1), /aria-valuenow="0"/)
  for (const value of [null, NaN]) {
    assert.match(render(value), /No target/)
    assert.doesNotMatch(render(value), /aria-valuenow=/)
  }
})

test('the approval inbox shows the first request and keeps other decision panels mounted but hidden', () => {
  const html = renderToStaticMarkup(createElement(ApprovalInbox, { items: [
    { id: 'a', label: 'First request', summary: createElement('span', {}, 'Alice'), content: createElement('input', { name: 'revision', defaultValue: '3' }) },
    { id: 'b', label: 'Second request', summary: createElement('span', {}, 'Bob'), content: createElement('input', { name: 'revision', defaultValue: '4' }) },
  ] }))
  assert.match(html, /aria-pressed="true"/)
  assert.match(html, /aria-pressed="false"/)
  assert.match(html, /aria-label="First request"/)
  assert.match(html, /aria-label="Second request"/)
  assert.match(html, /<section[^>]+inbox-panel[^>]+hidden=""/)
  assert.match(html, /name="revision" value="3"/)
  assert.match(html, /name="revision" value="4"/)
})
