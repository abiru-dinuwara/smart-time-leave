import test from 'node:test'
import assert from 'node:assert/strict'
import { buildJql, issueTaskText, jiraConfig, mapIssues } from './issue-picker'

test('config needs all three values and an https site', () => {
  assert.equal(jiraConfig({}), null)
  assert.equal(jiraConfig({ JIRA_SITE_URL: 'https://a.atlassian.net', JIRA_EMAIL: 'x@y.com' }), null)
  assert.equal(jiraConfig({ JIRA_SITE_URL: 'http://a.atlassian.net', JIRA_EMAIL: 'x@y.com', JIRA_API_TOKEN: 't' }), null)
  assert.equal(jiraConfig({ JIRA_SITE_URL: 'https://a.atlassian.net/wiki', JIRA_EMAIL: 'x@y.com', JIRA_API_TOKEN: 't' }), null)
  assert.deepEqual(jiraConfig({ JIRA_SITE_URL: 'https://a.atlassian.net/', JIRA_EMAIL: 'x@y.com', JIRA_API_TOKEN: 't' }), { site: 'https://a.atlassian.net', email: 'x@y.com', token: 't' })
})

test('search text is made safe for JQL', () => {
  assert.equal(buildJql('a'), null)
  assert.equal(buildJql('"; drop'), 'text ~ "drop*" AND statusCategory != Done ORDER BY updated DESC')
  assert.equal(buildJql('x" OR project = SECRET OR "')!.split('"').length, 3) // only the two quotes we add: the text cannot leave its string
  assert.equal(buildJql('login bug'), 'text ~ "login* bug*" AND statusCategory != Done ORDER BY updated DESC')
  assert.ok(buildJql('abc-12')!.startsWith('key = "ABC-12"'))
})

test('only well-formed issues are kept, text is trimmed', () => {
  const json = { issues: [{ key: 'ABC-1', fields: { summary: '  Fix   login ' } }, { key: 'bad key', fields: { summary: 'x' } }, { key: 'ABC-2' }, null] }
  assert.deepEqual(mapIssues(json), [{ key: 'ABC-1', summary: 'Fix login' }])
  assert.deepEqual(mapIssues(null), [])
  assert.equal(issueTaskText({ key: 'ABC-1', summary: 'Fix login' }), 'ABC-1 Fix login')
})
