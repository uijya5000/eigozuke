import { XMLParser } from 'fast-xml-parser'

const week = 7 * 86400000
const maxBytes = 1024 * 1024
const bankNames = ['SMBC', '三井住友銀行', 'SMFG', '三井住友フィナンシャルグループ', '三井住友FG', '三井住友銀']
const normalize = value => value.normalize('NFKC').toLowerCase().replace(/[^\p{L}\p{N}]/gu, '')
const bankKeys = bankNames.map(normalize)

function search(topic) {
  const words = topic.normalize('NFKC').split(/[\s、,/]+/u).filter(word => normalize(word))
  const bank = words.some(word => bankKeys.includes(normalize(word)))
  const rest = words.filter(word => !bankKeys.includes(normalize(word)))
  const terms = rest.map(normalize)
  const query = bank ? ['(' + bankNames.join(' OR ') + ')', ...rest].join(' ') : words.join(' ')
  const google = new URL('https://news.google.com/rss/search')
  google.search = new URLSearchParams({ q: query + ' when:7d', hl: 'ja', gl: 'JP', ceid: 'JP:ja' })
  const bing = new URL('https://www.bing.com/news/search')
  bing.search = new URLSearchParams({ q: query, format: 'rss', setlang: 'ja-jp', cc: 'JP' })
  return {
    feeds: query ? [google, bing] : [],
    relevant(title) {
      const key = normalize(title)
      return (!bank || bankKeys.some(alias => key.includes(alias))) && terms.every(term => key.includes(term))
    },
  }
}

const parser = new XMLParser({
  parseTagValue: false, removeNSPrefix: true, htmlEntities: true,
  isArray: name => name === 'item',
  maxNestedTags: 16,
})

async function readFeed(url) {
  const response = await fetch(url, {
    headers: { Accept: 'application/rss+xml, application/xml, text/xml' },
    redirect: 'error', signal: AbortSignal.timeout(3800),
  })
  if (!response.ok || Number(response.headers.get('content-length')) > maxBytes) {
    await response.body?.cancel()
    throw new Error()
  }
  const decoder = new TextDecoder('utf-8', { fatal: true })
  let size = 0, xml = ''
  for await (const chunk of response.body) {
    size += chunk.byteLength
    if (size > maxBytes) throw new Error()
    xml += decoder.decode(chunk, { stream: true })
  }
  xml += decoder.decode()
  if (/<!DOCTYPE|<!ENTITY/i.test(xml)) throw new Error()
  const channel = parser.parse(xml, true)?.rss?.channel
  if (channel == null || Array.isArray(channel)) throw new Error()
  return channel.item ?? []
}

// Some titles carry an extra layer of HTML inside CDATA or XML entities.
const entities = { amp: '&', lt: '<', gt: '>', apos: "'", quot: '"', nbsp: ' ' }
function text(value) {
  if (typeof value !== 'string') return ''
  return value.replace(/&(amp|lt|gt|apos|quot|nbsp|#(?:x[\da-fA-F]{1,6}|\d{1,7}));/g, (_, key) => {
    if (key[0] !== '#') return entities[key]
    const point = key[1] === 'x' ? parseInt(key.slice(2), 16) : Number(key.slice(1))
    return point <= 0x10ffff ? String.fromCodePoint(point) : ''
  }).replace(/<[^<>]{1,500}>/g, ' ').replace(/[\p{Cc}\p{Cf}\s]+/gu, ' ').trim()
}

function articleLink(raw) {
  if (typeof raw !== 'string' || raw.length > 4096) return
  try {
    let url = new URL(raw)
    if (url.username || url.password || url.port) return
    // Bing may wrap the publisher's HTTPS URL in a legacy HTTP tracking link.
    if (url.hostname === 'www.bing.com' && url.pathname === '/news/apiclick.aspx') {
      url = new URL(url.searchParams.get('url'))
    }
    if (url.protocol !== 'https:' || url.username || url.password || url.port) return
    const host = url.hostname.replace(/\.$/, '')
    if (!/^[a-z0-9.-]+\.[a-z]{2,}$/.test(host) ||
        /\.(localhost|local|internal|lan|home|arpa|onion|test|invalid|example)$/.test(host)) return
    url.hash = ''
    if (url.href.length <= 2048) return url.href
  } catch { /* Ignore a malformed item without discarding other sources. */ }
}

function headlines(items, relevant, now) {
  const candidates = []
  for (const item of items) {
    const source = text(item?.source ?? item?.Source)
    let title = text(item?.title)
    const suffix = ' - ' + source
    if (title.endsWith(suffix)) title = title.slice(0, -suffix.length).trim()
    const time = typeof item?.pubDate === 'string' ? Date.parse(item.pubDate) : NaN
    if (!source || !title || !Number.isFinite(time) || time > now || time < now - week) continue
    if (title.length > 360 || source.length > 120 || !relevant(title)) continue
    const url = articleLink(item.link)
    if (url) candidates.push({ title, source, publishedAt: new Date(time).toISOString(), url })
  }
  const result = []
  for (const item of candidates.sort((a, b) => b.publishedAt.localeCompare(a.publishedAt))) {
    if (result.some(r => r.url === item.url || normalize(r.title) === normalize(item.title))) continue
    result.push(item)
    if (result.length === 4) break
  }
  return result
}

export async function searchHeadlines(topic, now = new Date()) {
  if (typeof topic !== 'string' || !Number.isFinite(now.getTime())) return []
  const { feeds, relevant } = search(topic)
  let received = false
  for (const url of feeds) {
    try {
      const items = await readFeed(url)
      const found = headlines(items, relevant, now.getTime())
      if (found.length) return found
      received = true
    } catch { /* Fall through to the other fixed host without exposing the query. */ }
  }
  if (!received && feeds.length) throw new Error('ニュースを取得できませんでした。')
  return []
}
