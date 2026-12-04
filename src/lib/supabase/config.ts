function readEnv(name: string) {
  return process.env[name]?.trim()
}

export function getSupabaseConfig() {
  const url = readEnv('NEXT_PUBLIC_SUPABASE_URL')
  const key = readEnv('NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY') || readEnv('NEXT_PUBLIC_SUPABASE_ANON_KEY')
  if (!url || !key || key === 'YOUR-PUBLISHABLE-KEY') return null

  try {
    const endpoint = new URL(url)
    if (!['https:', 'http:'].includes(endpoint.protocol) || endpoint.username || endpoint.password
      || endpoint.search || endpoint.hash || endpoint.origin === 'https://your-project-id.supabase.co') return null

    // These server clients must act as the signed-in user under row-level security.
    if (!key.startsWith('sb_publishable_')) {
      const payload = key.split('.')[1]
      if (!payload || JSON.parse(Buffer.from(payload, 'base64url').toString()).role !== 'anon') return null
    }
  } catch {
    return null
  }

  return { url, key }
}
