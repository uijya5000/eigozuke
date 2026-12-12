// One daily public reading list per deployment. This module never receives
// passwords, meeting notes, voice data, or the roles entered for a lesson.
import { getCache } from '@vercel/functions'
import { searchHeadlines } from './news-feed.mjs'

export const defaultTopics = ['金融', 'SMBC']
const cache = getCache({ namespace: 'eigozuke-news-v1-' + (process.env.VERCEL_ENV || 'local') })
const planKey = 'morning-plan'
const day = 86400000
const inflight = new Map()
const jst = date => new Date(date.getTime() + 9 * 3600000).toISOString()
const isoDay = date => jst(date).slice(0, 10)

// Whitelist short public keywords. Never pass a whole request or pasted
// transcript to a search engine. Build query URLs in the feed module only.
export function parseTopics(value) {
  if (!Array.isArray(value) || !value.length || value.length > 3) return null
  const topics = []
  for (const raw of value) {
    if (typeof raw !== 'string' || raw.length > 100) return null
    const text = raw.normalize('NFKC').trim().replace(/ +/g, ' ')
    if (!/[\p{L}\p{N}]/u.test(text) || !/^[\p{L}\p{N}\p{M} .+&'’()・%\-]{1,40}$/u.test(text) ||
        /\bsk-|https?:|www\./i.test(text)) return null
    if (!topics.some(t => t.toLowerCase() === text.toLowerCase())) topics.push(text)
  }
  return topics
}

export async function readPlan() {
  const plan = await cache.get(planKey)
  if (plan?.topics?.length === 0) return { topics: [] }
  return { topics: parseTopics(plan?.topics) || defaultTopics }
}

export async function savePlan(topics) {
  // This cache is regional and evictable. The browser keeps a separate copy
  // of explicitly saved public topics so calls still work after eviction.
  await cache.set(planKey, { topics }, { name: 'morning-plan', ttl: 31536000 })
  const saved = await cache.get(planKey)
  if (JSON.stringify(saved?.topics) !== JSON.stringify(topics)) throw new Error('Plan unavailable')
  return { topics }
}

async function feed(topic, now) {
  // Allow a pre-6am lesson without suppressing the scheduled morning refresh.
  const slot = isoDay(now) + (jst(now).slice(11, 13) < '06' ? '-early' : '-morning')
  const key = 'feed:' + slot + ':' + topic
  const cached = await cache.get(key).catch(() => null)
  if (cached?.items?.length && cached.items.every(item =>
    Date.parse(item.publishedAt) >= now.getTime() - 7 * day && Date.parse(item.publishedAt) <= now.getTime())) return cached
  if (inflight.has(key)) return inflight.get(key)
  const pending = (async () => {
    const items = await searchHeadlines(topic, now)
    const result = { items, fetchedAt: now.toISOString() }
    if (items.length) await cache.set(key, result, { name: 'daily-headlines', ttl: 86400 }).catch(() => {})
    return result
  })()
  inflight.set(key, pending)
  try { return await pending }
  finally { inflight.delete(key) }
}

export async function bulletin(topics, now = new Date()) {
  const feeds = await Promise.allSettled(topics.map(topic => feed(topic, now)))
  const missing = topics.filter((_, i) => !feeds[i].value?.items?.length)
  const fetchedAt = feeds.map(item => item.value?.fetchedAt).filter(Boolean).sort()[0]
  const articles = []
  // Interleave topics so one busy feed cannot crowd the others out.
  for (let i = 0; i < 4 && articles.length < 6; i++) {
    for (const [j, result] of feeds.entries()) {
      const item = result.value?.items[i]
      if (!item || articles.some(a => a.title === item.title || a.url === item.url)) continue
      articles.push({ ...item, topic: topics[j] })
      if (articles.length === 6) break
    }
  }
  if (!articles.length) return { code: feeds.some(r => r.status === 'rejected') ? 'NEWS_UNAVAILABLE' : 'NEWS_EMPTY' }
  return { date: isoDay(now), fetchedAt, topics, articles, missing }
}
