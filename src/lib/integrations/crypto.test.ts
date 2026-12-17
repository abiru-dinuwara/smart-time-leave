import test from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes } from 'node:crypto'
import { CryptoConfigError, ctx, decrypt, DecryptError, encrypt, encryptionConfigured, parseKey, sha256Hex } from './crypto'

const key = randomBytes(32)

test('key: 32 random bytes as base64 or 64 hex characters are accepted; anything else is refused without echoing the value', () => {
  assert.equal(parseKey(key.toString('base64')).length, 32)
  assert.equal(parseKey(key.toString('hex')).length, 32)
  for (const bad of [undefined, '', 'short', randomBytes(16).toString('base64'), 'not base64 !!!', randomBytes(33).toString('hex')]) {
    assert.throws(() => parseKey(bad), (e: Error) => e instanceof CryptoConfigError && !e.message.includes(String(bad || 'x-never')))
  }
  assert.equal(encryptionConfigured(key.toString('base64')), true)
  assert.equal(encryptionConfigured('nope'), false)
})

test('encrypt/decrypt round trip; ciphertext is not the plain text and differs each time', () => {
  const c = ctx('user-1', 'google_calendar', 'refresh')
  const a = encrypt('1//refresh-token-value', c, key)
  const b = encrypt('1//refresh-token-value', c, key)
  assert.match(a, /^v1\.[\w-]+\.[\w-]+\.[\w-]+$/)
  assert.ok(!a.includes('refresh-token-value'))
  assert.notEqual(a, b)
  assert.equal(decrypt(a, c, key), '1//refresh-token-value')
})

test('a ciphertext is bound to the person and the purpose: copying it elsewhere fails', () => {
  const t = encrypt('secret', ctx('user-1', 'google_calendar', 'access'), key)
  assert.throws(() => decrypt(t, ctx('user-2', 'google_calendar', 'access'), key), DecryptError)   // another person's row
  assert.throws(() => decrypt(t, ctx('user-1', 'google_calendar', 'refresh'), key), DecryptError)  // another kind of secret
  assert.throws(() => decrypt(t, ctx('user-1', 'google_calendar', 'access'), randomBytes(32)), DecryptError) // another key
})

test('tampered or malformed values fail with a safe message', () => {
  const c = ctx('u', 'google_calendar', 'access')
  const t = encrypt('secret-value', c, key)
  const parts = t.split('.')
  const flipped = [parts[0], parts[1], parts[2], Buffer.from(Buffer.from(parts[3], 'base64url').map((x, i) => (i === 0 ? x ^ 1 : x))).toString('base64url')].join('.')
  for (const bad of [flipped, 'v2.a.b.c', 'garbage', '', 'v1.a.b']) {
    assert.throws(() => decrypt(bad, c, key), (e: Error) => e instanceof DecryptError && !e.message.includes('secret-value'))
  }
})

test('sha256Hex is the 64-character lower-case digest used for state hashes', () => {
  assert.match(sha256Hex('abc'), /^[0-9a-f]{64}$/)
  assert.equal(sha256Hex('abc'), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad')
})
