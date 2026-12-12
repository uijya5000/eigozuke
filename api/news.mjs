import { authorized, readJSON } from './coach.mjs'
import { bulletin, parseTopics, readPlan, savePlan } from '../daily-news.mjs'

// Cron can only warm public RSS feeds for the existing plan. It cannot change
// the plan, read back any keywords or initiate a paid request.
export default async function news(req, res) {
  const send = (status, data) => {
    res.statusCode = status
    res.setHeader('Cache-Control', 'private, no-store')
    res.setHeader('Content-Type', 'application/json; charset=utf-8')
    res.end(JSON.stringify(data))
  }
  const fail = (status, code) => send(status, { code })
  const { EIGOZUKE_PASSWORD: password, CRON_SECRET: secret } = process.env
  if (req.method === 'GET') {
    if (secret ? req.headers.authorization !== 'Bearer ' + secret :
        req.headers['user-agent'] !== 'vercel-cron/1.0') return fail(401, 'CRON')
    try {
      const { topics } = await readPlan()
      if (!topics.length) return send(200, { active: false })
      const result = await bulletin(topics)
      if (result.code === 'NEWS_UNAVAILABLE') return fail(502, result.code)
      return send(200, { active: true, count: result.articles?.length || 0 })
    } catch { return fail(503, 'NEWS_UNAVAILABLE') }
  }
  if (req.method !== 'POST') return fail(405, 'REQUEST')
  if (!password?.trim()) return fail(503, 'CONFIG')
  if (['cross-site', 'same-site'].includes(req.headers['sec-fetch-site'])) return fail(403, 'ORIGIN')
  if (!authorized(req.headers.authorization, password)) return fail(401, 'PASSWORD')
  if (!/^application\/json(?:\s*;|$)/i.test(req.headers['content-type'] ?? '')) return fail(415, 'REQUEST')
  let body
  try { body = await readJSON(req) }
  catch (e) { return fail(e instanceof RangeError ? 413 : 400, 'REQUEST') }
  if (!body || Object.keys(body).some(k => !['action', 'topics'].includes(k))) return fail(400, 'REQUEST')
  try {
    if (body.action === 'load') return send(200, await readPlan())
    if (body.action === 'stop') return send(200, await savePlan([]))
    const topics = parseTopics(body.topics)
    if (!topics) return fail(400, 'TOPICS')
    if (body.action === 'save') return send(200, await savePlan(topics))
    if (body.action !== 'preview') return fail(400, 'REQUEST')
    const result = await bulletin(topics)
    if (result.code) return fail(result.code === 'NEWS_EMPTY' ? 422 : 502, result.code)
    return send(200, result)
  } catch { return fail(503, 'NEWS_UNAVAILABLE') }
}
