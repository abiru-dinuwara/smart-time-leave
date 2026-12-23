import 'server-only'
import { createClient } from '@supabase/supabase-js'
import { getSupabaseConfig } from '@/lib/supabase/config'
import { selectKey } from '@/lib/supabase/admin-config'

/** Same server configuration as reminders. Only the bounded, service-only worker is exposed. */
export async function processQueuedPlans(limit = 12) {
  const config = getSupabaseConfig(), key = selectKey(process.env)
  if (!config || !key) return { processed: 0, error: 'server key required' }
  const db = createClient(config.url, key.key, { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } })
  let processed = 0
  // Cap work per invocation and stop once the database reports an empty queue.
  for (; processed < Math.max(0, Math.min(20, limit)); processed++) {
    const { data, error } = await db.rpc('process_next_project_replan')
    if (error) {
      const needsMigration = ['PGRST202', '42883'].includes(error.code)
      return { processed, error: needsMigration ? 'database update 0032 required' : 'project replan failed; queued job retained' }
    }
    if (data !== true) break
  }
  return { processed, error: null }
}

