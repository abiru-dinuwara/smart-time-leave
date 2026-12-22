import test from 'node:test'
import assert from 'node:assert/strict'
import { copyCalendarLink } from './clipboard'

const url = 'https://example.test/feeds/private-test-token.ics'

test('copies the complete subscription URL, not a shortened display value', async () => {
  let value = ''
  assert.equal(await copyCalendarLink(url, { writeText: async (text) => { value = text } }), true)
  assert.equal(value, url)
})

test('a rejected clipboard write does not claim success', async () => {
  assert.equal(await copyCalendarLink(url, { writeText: async () => { throw new Error('Not allowed') } }), false)
})

test('unavailable clipboard or empty URL returns false', async () => {
  assert.equal(await copyCalendarLink(url), false)
  assert.equal(await copyCalendarLink('', { writeText: async () => { assert.fail('must not copy') } }), false)
})
