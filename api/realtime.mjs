import { authorized, readJSON } from './coach.mjs'
import { bulletin, parseTopics } from '../daily-news.mjs'
import { lessonInstructions, lessonTools } from '../live-lesson.mjs'

// The app negotiates the WebRTC connection here. Audio flows directly between
// the browser and OpenAI. No API key or temporary bearer token goes to the page.
function offer(sdp, notes, lesson) {
  const session = {
    type: 'realtime',
    model: process.env.OPENAI_REALTIME_MODEL?.trim() || 'gpt-realtime-2.1',
    instructions: lessonInstructions(notes, lesson),
    tools: lessonTools,
    tool_choice: 'required',
    output_modalities: ['audio'],
    audio: {
      input: {
        transcription: { model: 'gpt-transcribe', languages: ['ja', 'en'] },
        turn_detection: {
          type: 'semantic_vad', eagerness: 'low',
          create_response: true, interrupt_response: true
        }
      },
      output: { voice: 'marin' }
    },
    tracing: null
  }
  // Only reasoning Realtime models accept this parameter.
  if (/^gpt-realtime-2([.-]|$)/.test(session.model)) session.parallel_tool_calls = false

  // Match the OpenAI SDK's filename-less, typed multipart fields.
  const form = new FormData()
  form.append('sdp', new Blob([sdp], { type: 'application/sdp' }), '')
  form.append('session', new Blob([JSON.stringify(session)], { type: 'application/json' }), '')
  return form
}

// Old installed clients send only sdp and notes. New modes are explicit and
// cannot supply headlines, tools, or any other Realtime session instructions.
function selectLesson(raw, notes) {
  if (raw === undefined) return { mode: 'meeting', level: 'standard' }
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return
  const { mode, level = 'standard' } = raw
  if (!['daily', 'meeting', 'topic', 'news'].includes(mode) ||
      !['easy', 'standard', 'advanced'].includes(level)) return
  if ((mode === 'meeting') !== Boolean(notes)) return
  const lesson = { mode, level }
  for (const field of ['learnerRole', 'aiRole', 'topic']) {
    const value = raw[field]
    if (value == null) continue
    if (typeof value !== 'string' || /[\u0000-\u001f]/.test(value) ||
        [...value].length > (field === 'topic' ? 120 : 60)) return
    if (value.trim()) lesson[field] = value.trim()
  }
  if (mode === 'topic' && !lesson.topic) return
  if (mode === 'meeting' || mode === 'news') delete lesson.topic
  if (mode === 'news') {
    const topics = parseTopics(raw.topics)
    if (!topics) return
    lesson.topics = topics
  }
  return lesson
}

function audioSDP(sdp) {
  return typeof sdp === 'string' && /^v=0\r?\n/.test(sdp) && /^m=audio \d+ /m.test(sdp) && !sdp.includes('\0')
}

const billingCodes = new Set(['insufficient_quota', 'billing_hard_limit_reached', 'billing_not_active'])

export default async function realtime(req, res) {
  const send = (status, data) => {
    res.statusCode = status
    res.setHeader('Cache-Control', 'private, no-store')
    res.setHeader('Content-Type', 'application/json; charset=utf-8')
    res.end(JSON.stringify(data))
  }
  const fail = (status, code, error) => send(status, { error, code })
  const key = process.env.OPENAI_API_KEY?.trim()
  const password = process.env.EIGOZUKE_PASSWORD
  const configured = Boolean(key && password?.trim())
  if (req.method === 'GET') return send(200, { configured })
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'GET, POST')
    return fail(405, 'REQUEST', 'この操作には対応していません。')
  }
  if (!configured) return fail(503, 'CONFIG', '音声対話の設定が完了していません。')
  if (['cross-site', 'same-site'].includes(req.headers['sec-fetch-site'])) {
    return fail(403, 'ORIGIN', 'アプリと同じサイトから接続してください。')
  }
  if (!authorized(req.headers.authorization, password)) return fail(401, 'PASSWORD', '練習用パスワードを確認してください。')
  if (!/^application\/json(?:\s*;|$)/i.test(req.headers['content-type'] ?? '')) {
    return fail(415, 'REQUEST', 'JSON形式で送信してください。')
  }

  let body
  try {
    body = await readJSON(req)
  } catch (error) {
    if (error instanceof RangeError) return fail(413, 'REQUEST', '送信するデータが大きすぎます。')
    return fail(400, 'REQUEST', '入力データを読み取れませんでした。')
  }
  const { sdp, notes = '' } = body ?? {}
  if (!audioSDP(sdp)) return fail(400, 'SDP', '音声の接続情報が無効です。再接続してください。')
  if (typeof notes !== 'string' || [...notes].length > 6000) return fail(400, 'REQUEST', 'メモは6000文字以内で入力してください。')

  const lesson = selectLesson(body.lesson, notes.trim())
  if (!lesson) return fail(400, 'LESSON', '選択した会話のテーマや設定を確認してください。')
  let news
  if (lesson.mode === 'news') {
    news = await bulletin(lesson.topics)
    if (news.code === 'NEWS_EMPTY') return fail(422, news.code, '直近7日間に該当する見出しがありません。')
    if (news.code) return fail(502, news.code, 'ニュースを取得できませんでした。')
    lesson.topic = [...new Set(news.articles.map(item => item.topic))].join(' / ')
    lesson.articles = news.articles
  }

  const signal = AbortSignal.timeout(25000)
  const timeout = () => fail(504, 'TIMEOUT', '音声対話の接続がタイムアウトしました。再接続してください。')
  try {
    const response = await fetch('https://api.openai.com/v1/realtime/calls', {
      method: 'POST',
      headers: { Authorization: 'Bearer ' + key, Accept: 'application/sdp' },
      body: offer(sdp, notes.trim(), lesson),
      redirect: 'error',
      signal
    })
    if (response.ok) {
      const answer = await response.text()
      if (!audioSDP(answer)) return fail(502, 'SDP', '音声の接続情報を受け取れませんでした。再接続してください。')
      return send(200, { sdp: answer, news })
    }

    // Use known provider codes only. Messages can include notes or secrets.
    const status = response.status
    const error = (await response.json().catch(() => null))?.error ?? {}
    if (signal.aborted || status === 408 || status === 504) return timeout()
    if (status === 402 || billingCodes.has(error.code) || billingCodes.has(error.type)) {
      return fail(402, 'BILLING', 'OpenAI APIの残高と課金設定を確認してください。')
    }
    if (status === 429) return fail(429, 'LIMIT', '接続が集中しています。少し待ってから再度お試しください。')
    if (status === 401 || error.code === 'invalid_api_key') {
      return fail(502, 'API_KEY', 'サーバーのOpenAI APIキーを確認してください。')
    }
    if (status === 403 || error.code === 'model_not_found') {
      return fail(403, 'MODEL', 'OpenAIの音声モデルとプロジェクトの利用権限を確認してください。')
    }
    if (status === 400) {
      if (error.param === 'sdp' || error.code === 'invalid_sdp') {
        return fail(400, 'SDP', '音声の接続情報が拒否されました。再接続してください。')
      }
      return fail(400, 'SETTINGS', 'OpenAIが音声対話の設定を受け付けませんでした。')
    }
  } catch (error) {
    if (signal.aborted || error?.name === 'TimeoutError') return timeout()
    return fail(502, 'NETWORK', 'サーバーからOpenAIに接続できませんでした。時間をおいてお試しください。')
  }
  return fail(502, 'PROVIDER', '音声対話に接続できませんでした。時間をおいて再度お試しください。')
}
