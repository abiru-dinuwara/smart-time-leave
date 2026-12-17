import test from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes } from 'node:crypto'
import { jiraConfigStatus, JIRA_CALLBACK_PATH, JIRA_SCOPES } from './config'

const KEY = randomBytes(32).toString('base64')
const base = { JIRA_OAUTH_CLIENT_ID: 'id', JIRA_OAUTH_CLIENT_SECRET: 'secret', JIRA_OAUTH_REDIRECT_URI: `https://app.example.com${JIRA_CALLBACK_PATH}`, INTEGRATION_TOKEN_ENCRYPTION_KEY: KEY, SUPABASE_SERVICE_ROLE_KEY: 'k' }

test('Jira is configured when every server setting is present', () => {
  const s = jiraConfigStatus(base)
  assert.equal(s.ok, true)
})

test('missing settings are reported by NAME only, never by value', () => {
  const s = jiraConfigStatus({ JIRA_OAUTH_CLIENT_ID: 'id' })
  assert.equal(s.ok, false)
  if (!s.ok) {
    assert.deepEqual(s.missing.sort(), ['INTEGRATION_TOKEN_ENCRYPTION_KEY', 'JIRA_OAUTH_CLIENT_SECRET', 'JIRA_OAUTH_REDIRECT_URI', 'SUPABASE_SERVICE_ROLE_KEY'])
    assert.ok(!JSON.stringify(s).includes('id"'))
  }
})

test('the older company-wide JIRA_SITE_URL / JIRA_API_TOKEN picker settings are NOT used for the per-employee connection', () => {
  const s = jiraConfigStatus({ JIRA_SITE_URL: 'https://x.atlassian.net', JIRA_EMAIL: 'a@b.c', JIRA_API_TOKEN: 't', INTEGRATION_TOKEN_ENCRYPTION_KEY: KEY, SUPABASE_SERVICE_ROLE_KEY: 'k' })
  assert.equal(s.ok, false)
})

test('the redirect address must be https (http only for localhost) and end with the callback path', () => {
  assert.equal(jiraConfigStatus({ ...base, JIRA_OAUTH_REDIRECT_URI: `http://app.example.com${JIRA_CALLBACK_PATH}` }).ok, false)
  assert.equal(jiraConfigStatus({ ...base, JIRA_OAUTH_REDIRECT_URI: `http://localhost:3000${JIRA_CALLBACK_PATH}` }).ok, true)
  assert.equal(jiraConfigStatus({ ...base, JIRA_OAUTH_REDIRECT_URI: 'https://app.example.com/api/other' }).ok, false)
  assert.equal(jiraConfigStatus({ ...base, JIRA_OAUTH_REDIRECT_URI: `https://app.example.com${JIRA_CALLBACK_PATH}?x=1` }).ok, false)
  assert.equal(jiraConfigStatus({ ...base, JIRA_OAUTH_REDIRECT_URI: 'not a url' }).ok, false)
})

test('only read scopes plus offline_access are requested: no write scope exists', () => {
  assert.deepEqual([...JIRA_SCOPES].sort(), ['offline_access', 'read:jira-user', 'read:jira-work', 'read:me'])
  assert.ok(JIRA_SCOPES.every((s) => !/write|manage|delete/.test(s)))
})
