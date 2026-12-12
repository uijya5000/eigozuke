// The build supplies a content hash and the exact public files for this lesson.
const scope = new URL('./', self.location.href).pathname
const prefix = 'eigozuke-' + encodeURIComponent(scope) + '-'
const CACHE = prefix + 'c5a96371072eb6c2'
const FILES = ["index.html","style.css","player.js","voice.js","manifest.webmanifest","sea.svg","lesson.m4a","icon.png","phrases.js"]

function canonicalPath(url) {
  return url.pathname === scope + 'index.html' ? scope : url.pathname
}

const paths = new Set(FILES.map(file => {
  const url = new URL(file, self.location.href)
  if (url.origin !== self.location.origin) throw new Error('Unexpected external asset')
  return canonicalPath(url)
}))

self.addEventListener('install', event => {
  event.waitUntil((async () => {
    const cache = await caches.open(CACHE)
    await cache.addAll([...paths].map(path =>
      new Request(new URL(path, self.location.origin), { cache: 'reload', redirect: 'error' })
    ))
    await self.skipWaiting()
  })())
})

self.addEventListener('activate', event => {
  event.waitUntil((async () => {
    const keys = await caches.keys()
    await Promise.all(keys.filter(k => k.startsWith(prefix) && k !== CACHE).map(k => caches.delete(k)))
    await self.clients.claim()
  })())
})

// Safari probes the first two bytes and then seeks within the same recording.
// Always slice the complete cached response. Never cache a 206 fragment.
async function ranged(response, request) {
  const range = request.headers.get('Range')
  const match = range?.match(/^bytes=(\d*)-(\d*)$/i)
  if (!match || (!match[1] && !match[2])) return response

  const validator = request.headers.get('If-Range')
  if (validator && validator !== response.headers.get('ETag') &&
      validator !== response.headers.get('Last-Modified')) return response

  const data = await response.arrayBuffer()
  const size = data.byteLength
  const start = match[1] ? Number(match[1]) : Math.max(0, size - Number(match[2]))
  const end = match[1] && match[2] ? Math.min(Number(match[2]), size - 1) : size - 1
  if (start > end || start >= size) {
    return new Response(null, {
      status: 416,
      headers: { 'Accept-Ranges': 'bytes', 'Content-Range': 'bytes */' + size }
    })
  }
  const headers = new Headers(response.headers)
  headers.delete('Content-Encoding')
  headers.set('Accept-Ranges', 'bytes')
  headers.set('Content-Range', `bytes ${start}-${end}/${size}`)
  headers.set('Content-Length', String(end - start + 1))
  return new Response(data.slice(start, end + 1), { status: 206, headers })
}

self.addEventListener('fetch', event => {
  const request = event.request
  const url = new URL(request.url)
  const path = canonicalPath(url)
  if (request.method !== 'GET' || url.origin !== self.location.origin || !paths.has(path)) return

  event.respondWith((async () => {
    try {
      const cache = await caches.open(CACHE)
      const hit = await cache.match(path)
      if (hit) return await ranged(hit, request)
    } catch {
      // Safari may reclaim website data or disable storage.
    }
    return fetch(request)
  })())
})
