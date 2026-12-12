import { authorized, readJSON } from './coach.mjs'

const maxClipBytes = 30 * 24000 * 2
const billingCodes = new Set(['insufficient_quota', 'billing_hard_limit_reached', 'billing_not_active'])
const messages = {
  CONFIG: '音声を作成するためのサーバー設定が完了していません。',
  REQUEST: '日本語と英語のフレーズを確認してください。',
  PASSWORD: '練習用パスワードを確認してください。',
  ORIGIN: 'アプリと同じサイトから接続してください。',
  BILLING: 'OpenAI APIの残高と課金設定を確認してください。',
  LIMIT: '接続が集中しています。少し待ってから再度お試しください。',
  API_KEY: 'サーバーのOpenAI APIキーを確認してください。',
  MODEL: 'OpenAIの音声モデルとプロジェクトの利用権限を確認してください。',
  NETWORK: 'サーバーからOpenAIに接続できませんでした。',
  TIMEOUT: '音声の作成がタイムアウトしました。',
  PROVIDER: '音声を作成できませんでした。時間をおいて再度お試しください。'
}

function valid(text, max) {
  return typeof text === 'string' && text.trim() && [...text].length <= max &&
    !/[\p{Cc}\p{Zl}\p{Zp}]/u.test(text)
}

class SpeechError extends Error {}

async function providerCode(response) {
  const { status } = response
  const error = (await response.json().catch(() => null))?.error ?? {}
  if (status === 408 || status === 504) return 'TIMEOUT'
  if (status === 402 || billingCodes.has(error.code) || billingCodes.has(error.type)) return 'BILLING'
  if (status === 429) return 'LIMIT'
  if (status === 401 || error.code === 'invalid_api_key') return 'API_KEY'
  if (status === 403 || status === 404 || error.code === 'model_not_found') return 'MODEL'
  return 'PROVIDER'
}

async function speech(input, language, key, signal) {
  const response = await fetch('https://api.openai.com/v1/audio/speech', {
    method: 'POST', redirect: 'error', signal,
    headers: { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      model: 'gpt-4o-mini-tts', voice: 'coral', response_format: 'pcm', input,
      instructions: 'Read only the supplied ' + language + ' phrase clearly at a natural pace. Add no extra words.'
    })
  })
  if (!response.ok) throw new SpeechError(await providerCode(response))
  // Bound the stream even when the provider omits Content-Length. A pair of
  // 30-second clips stays below the function's response size limit.
  if (!response.body || Number(response.headers.get('Content-Length')) > maxClipBytes ||
      !/^(?:audio\/(?:pcm|l16|x-pcm)|application\/octet-stream)(?:;|$)/i.test(response.headers.get('Content-Type'))) {
    throw new SpeechError('PROVIDER')
  }
  const parts = []
  let size = 0
  for await (const chunk of response.body) {
    size += chunk.length
    if (size > maxClipBytes) throw new SpeechError('PROVIDER')
    parts.push(chunk)
  }
  if (!size || size % 2) throw new SpeechError('PROVIDER')
  return Buffer.concat(parts, size)
}

function sameOrigin(headers) {
  if (['cross-site', 'same-site'].includes(headers['sec-fetch-site'])) return false
  if (!headers.origin) return true
  try {
    const origin = new URL(headers.origin)
    const protocol = headers['x-forwarded-proto']
    return /^https?:$/.test(origin.protocol) && origin.host === headers.host &&
      (!protocol || origin.protocol === protocol + ':')
  } catch {
    return false
  }
}

export default async function phraseAudio(req, res) {
  res.setHeader('Cache-Control', 'private, no-store')
  const fail = (status, code) => {
    res.statusCode = status
    res.setHeader('Content-Type', 'application/json; charset=utf-8')
    res.end(JSON.stringify({ code, error: messages[code] }))
  }
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST')
    return fail(405, 'REQUEST')
  }
  const key = process.env.OPENAI_API_KEY?.trim()
  const password = process.env.EIGOZUKE_PASSWORD
  if (!key || !password?.trim()) return fail(503, 'CONFIG')
  if (!sameOrigin(req.headers)) return fail(403, 'ORIGIN')
  if (!authorized(req.headers.authorization, password)) return fail(401, 'PASSWORD')
  if (!/^application\/json(?:\s*;|$)/i.test(req.headers['content-type'] ?? '')) return fail(415, 'REQUEST')
  let pair
  try {
    pair = await readJSON(req)
  } catch (error) {
    return fail(error instanceof RangeError ? 413 : 400, 'REQUEST')
  }
  if (!valid(pair?.japanese, 100) || !valid(pair?.english, 180) || Object.keys(pair).length !== 2) {
    return fail(400, 'REQUEST')
  }
  if (req.aborted || res.destroyed) return

  const controller = new AbortController()
  const timeout = setTimeout(() => controller.abort(), 35000)
  const disconnect = () => controller.abort()
  res.once?.('close', disconnect)
  try {
    const [japanese, english] = await Promise.all([
      speech(pair.japanese, 'Japanese', key, controller.signal),
      speech(pair.english, 'English', key, controller.signal)
    ])
    if (controller.signal.aborted) throw new SpeechError('TIMEOUT')
    const audio = Buffer.concat([japanese, english])
    res.statusCode = 200
    res.setHeader('Content-Type', 'application/octet-stream')
    res.setHeader('Content-Length', audio.length)
    res.setHeader('X-Japanese-Bytes', japanese.length)
    res.end(audio)
  } catch (error) {
    const code = controller.signal.aborted || error?.name === 'TimeoutError' ? 'TIMEOUT' :
      error instanceof SpeechError ? error.message : 'NETWORK'
    controller.abort()
    const status = { TIMEOUT: 504, BILLING: 402, LIMIT: 429, MODEL: 403 }[code] ?? 502
    if (!res.destroyed) return fail(status, code)
  } finally {
    clearTimeout(timeout)
    res.off?.('close', disconnect)
  }
}
