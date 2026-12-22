// Client-only clipboard operation. Never logs or transmits the private URL.
export async function copyCalendarLink(url: string, clipboard?: Pick<Clipboard, 'writeText'>): Promise<boolean> {
  if (!url || !clipboard) return false
  try {
    await clipboard.writeText(url)
    return true
  } catch {
    return false
  }
}
