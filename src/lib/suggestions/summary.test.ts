import test from 'node:test'
import assert from 'node:assert/strict'
import { syncSummary } from './summary'

const zero = { inserted: 0, updated: 0, withdrawn: 0, recorded_changes: 0, unchanged: 0 }

test('empty calendar: says so plainly', () => {
  assert.match(syncSummary({ counts: zero, skipped: {}, found: 0 }, true), /No finished meetings found .* today/)
  assert.match(syncSummary({ counts: zero, skipped: {}, found: 0 }, false), /this day/)
})

test('missing guests and Free are separate explanations with an explicit recovery action', () => {
  const message = syncSummary({ counts: zero, skipped: { no_visible_guests: 1, free: 1 }, found: 0 }, false)
  assert.match(message, /no other guest visible in the Google response/)
  assert.match(message, /marked Free in Google Calendar/)
  assert.match(message, /tick "Include busy events without visible guests"/)
  assert.ok(!message.includes('personal'))
})

test('counts, singular/plural, skips and recorded changes are explained', () => {
  const s = syncSummary({ counts: { ...zero, inserted: 1, unchanged: 2, withdrawn: 1, recorded_changes: 2 }, skipped: { all_day: 1, declined: 2, cancelled: 3 }, found: 3 }, true)
  assert.match(s, /3 finished meetings found: 1 new suggestion, 2 already listed/)
  assert.match(s, /1 suggestion was removed/)
  assert.match(s, /2 meetings you already decided on have changed/)
  assert.match(s, /Skipped: 1 all-day, 2 declined by you, 3 cancelled\./)
})

import { jiraSyncSummary } from './summary'

test('Jira summary: worklogs and issues you moved are reported, with the "enter the hours yourself" notice', () => {
  const s = jiraSyncSummary({ counts: { inserted: 3, updated: 0, withdrawn: 0, recorded_changes: 0, unchanged: 0 }, skipped: {}, worklogs: 2, activities: 1, activityNote: null }, true)
  assert.ok(s.includes('2 worklogs')); assert.ok(s.includes('1 issue you moved')); assert.ok(s.includes('you must enter them')); assert.ok(s.includes('3 new suggestions'))
})

test('Jira summary: empty day, removed items, recorded changes, skipped items and the activity note', () => {
  assert.ok(jiraSyncSummary({ counts: { inserted: 0, updated: 0, withdrawn: 0, recorded_changes: 0, unchanged: 0 }, skipped: {}, worklogs: 0, activities: 0, activityNote: null }, false).startsWith('No Jira worklogs'))
  const s = jiraSyncSummary({ counts: { inserted: 0, updated: 1, withdrawn: 2, recorded_changes: 1, unchanged: 0 }, skipped: { crosses_midnight: 1, no_duration: 2 }, worklogs: 1, activities: 0, activityNote: 'This Jira site could not list your status changes, so only worklogs were imported.' }, true)
  assert.ok(s.includes('2 Jira suggestions were removed')); assert.ok(s.includes('your timesheet was not touched')); assert.ok(s.includes('1 worklogs running past midnight') || s.includes('1 worklogs running past midnight,'))
  assert.ok(s.includes('only worklogs were imported'))
})
