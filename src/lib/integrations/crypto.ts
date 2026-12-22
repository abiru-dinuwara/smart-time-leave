// Encryption of integration tokens at rest (update 0019).
//
// AES-256-GCM with a random 96-bit nonce per value. The key comes from the server-only
// variable INTEGRATION_TOKEN_ENCRYPTION_KEY (32 random bytes, base64 or 64 hex characters).
// Every value is bound to a context string (person + provider + purpose) as
// authenticated data, so a ciphertext copied into another person's row, or used as a
// different kind of secret, fails to decrypt.
//
// Format: "v1.<nonce>.<tag>.<ciphertext>" (each part base64url).
// Nothing here logs or returns key material, and error messages never contain a value.
import { createCipheriv, createDecipheriv, createHash, randomBytes } from 'node:crypto'

export class CryptoConfigError extends Error {}
export class DecryptError extends Error {}

/** Parse the configured key. Throws CryptoConfigError (without echoing the value) when it is unusable. */
export function parseKey(raw: string | undefined): Buffer {
  const v = (raw ?? '').trim()
  if (!v) throw new CryptoConfigError('INTEGRATION_TOKEN_ENCRYPTION_KEY is not set.')
  let key: Buffer | null = null
  if (/^[0-9a-fA-F]{64}$/.test(v)) key = Buffer.from(v, 'hex')
  else if (/^[A-Za-z0-9+/_-]+={0,2}$/.test(v)) {
    const b = Buffer.from(v, 'base64')
    if (b.length === 32) key = b
  }
  if (!key || key.length !== 32) throw new CryptoConfigError('INTEGRATION_TOKEN_ENCRYPTION_KEY must be 32 random bytes (base64 or 64 hex characters).')
  return key
}

export const encryptionConfigured = (raw: string | undefined) => {
  try { parseKey(raw); return true } catch { return false }
}

const b64 = (b: Buffer) => b.toString('base64url')

export function encrypt(plain: string, context: string, key: Buffer): string {
  const iv = randomBytes(12)
  const c = createCipheriv('aes-256-gcm', key, iv)
  c.setAAD(Buffer.from(context, 'utf8'))
  const ct = Buffer.concat([c.update(plain, 'utf8'), c.final()])
  return ['v1', b64(iv), b64(c.getAuthTag()), b64(ct)].join('.')
}

export function decrypt(token: string, context: string, key: Buffer): string {
  const parts = token.split('.')
  if (parts.length !== 4 || parts[0] !== 'v1') throw new DecryptError('Unsupported stored value.')
  try {
    const d = createDecipheriv('aes-256-gcm', key, Buffer.from(parts[1], 'base64url'))
    d.setAAD(Buffer.from(context, 'utf8'))
    d.setAuthTag(Buffer.from(parts[2], 'base64url'))
    return Buffer.concat([d.update(Buffer.from(parts[3], 'base64url')), d.final()]).toString('utf8')
  } catch {
    throw new DecryptError('Stored value could not be decrypted.')
  }
}

/** Context strings: what a ciphertext is bound to. */
export const ctx = (userId: string, provider: string, purpose: 'access' | 'refresh' | 'pkce') => `${provider}:${purpose}:${userId}`

export const sha256Hex = (s: string) => createHash('sha256').update(s).digest('hex')
