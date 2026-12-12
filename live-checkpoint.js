// Only a tab that was hidden during an opted-in call needs a reload marker.
// Reconnecting with the password or the previous question is memory-only.
const key = 'eigo.live.progress.v1'
const ttl = 300000

export function saveCheckpoint(progress) {
  try {
    if (!progress) return sessionStorage.removeItem(key)
    const { goal, count, muted, elapsed, delay } = progress
    sessionStorage.setItem(key, JSON.stringify({ goal, count, muted, elapsed, delay, at: Date.now() }))
  } catch { /* Storage may be unavailable in private browsing. */ }
}

export function takeCheckpoint() {
  try {
    const saved = sessionStorage.getItem(key)
    sessionStorage.removeItem(key)
    if (!saved) return
    const { goal, count, muted, elapsed, delay, at } = JSON.parse(saved)
    if (!Number.isSafeInteger(at) || at > Date.now() || Date.now() - at >= ttl ||
        ![1, 3, 5, 10].includes(goal) || !Number.isInteger(count) || count < 0 || count >= goal ||
        !Number.isInteger(elapsed) || elapsed < 0 || elapsed >= 600000 || typeof muted !== 'boolean' ||
        ![0, 10000, 30000, 60000, 180000].includes(delay)) return
    return { goal, count, muted, elapsed, delay }
  } catch { /* A missing or unusable snapshot starts a fresh lesson. */ }
}
