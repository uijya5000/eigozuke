// The speech endpoint returns signed 16-bit little-endian mono samples.
const sampleRate = 24000
const bytesPerSecond = sampleRate * 2
const maxClipBytes = 30 * bytesPerSecond

export function validPair(pair) {
  const valid = (text, max) => typeof text === 'string' && text.trim() &&
    !/[\p{Cc}\p{Zl}\p{Zp}]/u.test(text) && [...text].length <= max
  return valid(pair?.japanese, 100) && valid(pair?.english, 180)
}

const messages = {
  ABORTED: '音声の作成をキャンセルしました。',
  PASSWORD: '練習用パスワードを確認してください。',
  CONFIG: '音声を作成するためのサーバー設定が完了していません。',
  ORIGIN: 'アプリと同じサイトから接続してください。',
  REQUEST: '日本語と英語のフレーズを確認してください。',
  BILLING: 'OpenAI APIの残高と課金設定を確認してください。',
  LIMIT: '接続が集中しています。少し待ってから再度お試しください。',
  API_KEY: 'サーバーのOpenAI APIキーを確認してください。',
  MODEL: 'OpenAIの音声モデルとプロジェクトの利用権限を確認してください。',
  NETWORK: '音声の作成中に通信が途切れました。接続を確認してください。',
  TIMEOUT: '音声の作成がタイムアウトしました。時間をおいて再度お試しください。',
  PROVIDER: '音声を作成できませんでした。時間をおいて再度お試しください。'
}

// Never show arbitrary provider or proxy text.
function audioError(code) {
  if (typeof code !== 'string' || !Object.hasOwn(messages, code)) code = 'PROVIDER'
  const error = new Error(messages[code])
  error.code = code
  if (code === 'ABORTED') error.name = 'AbortError'
  return error
}

async function loadPair({ japanese, english }, password, controller) {
  const timeout = setTimeout(() => controller.abort(audioError('TIMEOUT')), 45000)
  try {
    const response = await fetch(new URL('./api/phrase-audio', import.meta.url), {
      method: 'POST', mode: 'same-origin', cache: 'no-store', redirect: 'error',
      signal: controller.signal,
      headers: { Authorization: 'Bearer ' + encodeURIComponent(password), 'Content-Type': 'application/json' },
      body: JSON.stringify({ japanese, english })
    })
    if (!response.ok) {
      const body = await response.json().catch(() => null)
      throw audioError(body?.code ?? (response.status === 401 ? 'PASSWORD' : 'PROVIDER'))
    }
    const split = Number(response.headers.get('X-Japanese-Bytes'))
    // Content-Length can describe compressed bytes before browser decoding.
    const size = response.headers.has('Content-Encoding') ? 0 : Number(response.headers.get('Content-Length'))
    if (!Number.isInteger(split) || split < 2 || split % 2 || split > maxClipBytes ||
        size > split + maxClipBytes || !/^application\/octet-stream(?:;|$)/i.test(response.headers.get('Content-Type'))) {
      throw audioError('PROVIDER')
    }
    const bytes = new Uint8Array(await response.arrayBuffer())
    if (bytes.length % 2 || bytes.length <= split || bytes.length - split > maxClipBytes ||
        (size && size !== bytes.length)) throw audioError('PROVIDER')
    return [bytes.subarray(0, split), bytes.subarray(split)]
  } finally {
    clearTimeout(timeout)
  }
}

function wavHeader(size) {
  const header = new DataView(new ArrayBuffer(44))
  const tag = (offset, name) => {
    for (let i = 0; i < name.length; i++) header.setUint8(offset + i, name.charCodeAt(i))
  }
  tag(0, 'RIFF')
  header.setUint32(4, size + 36, true)
  tag(8, 'WAVEfmt ')
  header.setUint32(16, 16, true)
  header.setUint16(20, 1, true) // PCM
  header.setUint16(22, 1, true) // mono
  header.setUint32(24, sampleRate, true)
  header.setUint32(28, bytesPerSecond, true)
  header.setUint16(32, 2, true)
  header.setUint16(34, 16, true)
  tag(36, 'data')
  header.setUint32(40, size, true)
  return header
}

function assemble(phrases, clips) {
  // Derive every timestamp from the actual PCM offsets so seeks stay aligned.
  const think = new Uint8Array(3 * bytesPerSecond)
  const pause = new Uint8Array(.7 * bytesPerSecond)
  const tail = new Uint8Array(.9 * bytesPerSecond)
  const parts = []
  let size = 0
  const append = clip => {
    parts.push(clip)
    size += clip.length
    return size
  }
  const timed = phrases.map((phrase, i) => {
    const [japanese, english] = clips[i]
    const offset = size
    const gap = (append(japanese) - offset) / bytesPerSecond
    const answer = (append(think) - offset) / bytesPerSecond
    append(english)
    const repeat = (append(pause) - offset) / bytesPerSecond
    append(english)
    const end = append(tail) / bytesPerSecond
    return { ...phrase, start: offset / bytesPerSecond, gap, answer, repeat, end }
  })
  const audio = new Blob([wavHeader(size), ...parts], { type: 'audio/wav' })
  return { audio, phrases: timed }
}

export async function createLessonAudio({ password, phrases, signal, onProgress }) {
  if (signal?.aborted) throw audioError('ABORTED')
  if (typeof password !== 'string' || !password.trim()) throw audioError('PASSWORD')
  if (!Array.isArray(phrases) || !phrases.length || phrases.length > 10 ||
      !phrases.every(validPair)) throw audioError('REQUEST')

  const controller = new AbortController()
  const cancel = () => controller.abort(audioError('ABORTED'))
  signal?.addEventListener('abort', cancel)
  const clips = []
  let next = 0, completed = 0
  async function worker() {
    while (!controller.signal.aborted && next < phrases.length) {
      const i = next++
      clips[i] = await loadPair(phrases[i], password, controller)
      if (!controller.signal.aborted) onProgress?.(++completed)
    }
  }
  try {
    await Promise.all([worker(), worker()])
    if (controller.signal.aborted) throw controller.signal.reason
    return assemble(phrases, clips)
  } catch (error) {
    const code = controller.signal.aborted ? controller.signal.reason?.code ?? 'ABORTED' : error?.code ?? 'NETWORK'
    controller.abort()
    throw audioError(code)
  } finally {
    signal?.removeEventListener('abort', cancel)
  }
}
