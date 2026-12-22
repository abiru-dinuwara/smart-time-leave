import test from 'node:test'
import assert from 'node:assert/strict'
import { periodRange } from './utilisation'

test('last 3 months is the current and two preceding calendar months, including short years and year changes', () => {
  assert.deepEqual(periodRange('quarter','2026-03-15'), {from:'2026-01-01',to:'2026-03-15',unit:'month'})
  assert.deepEqual(periodRange('quarter','2026-01-20'), {from:'2025-11-01',to:'2026-01-20',unit:'month'})
  assert.deepEqual(periodRange('quarter','2024-03-01'), {from:'2024-01-01',to:'2024-03-01',unit:'month'})
})
