import { authorized, readJSON } from './coach.mjs'
import { lessonInstructions, lessonTools } from '../live-lesson.mjs'

// The app negotiates the WebRTC connection here. Audio flows directly between
// the browser and OpenAI. No API key or temporary bearer token goes to the page.
function offer(sdp, notes) {
  const session = {
    type: 'realtime',
    model: process.env.OPENAI_REALTIME_MODEL?.trim() || 'gpt-realtime-2.1',
    instructions: lessonInstructions(notes),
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

function audioSDP(sdp) {
  return typeof sdp === 'string' && /^v=0\r?\n/.test(sdp) && /^m=audio \d+ /m.test(sdp) && !sdp.includes('\0')
}

export default async function realtime(req, res) {
  const send = (status, data) => {
    res.statusCode = status
    res.setHeader('Cache-Control', 'private, no-store')
    res.setHeader('Content-Type', 'application/json; charset=utf-8')
    res.end(JSON.stringify(data))
  }
  const fail = (status, error) => send(status, { error })
  const { OPENAI_API_KEY: key, EIGOZUKE_PASSWORD: password } = process.env
  const configured = Boolean(key?.trim() && password?.trim())
  if (req.method === 'GET') return send(200, { configured })
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'GET, POST')
    return fail(405, 'この操作には対応していません。')
  }
  if (!configured) return fail(503, '音声対話の設定が完了していません。')
  if (['cross-site', 'same-site'].includes(req.headers['sec-fetch-site'])) {
    return fail(403, 'アプリと同じサイトから接続してください。')
  }
  if (!authorized(req.headers.authorization, password)) return fail(401, '練習用パスワードを確認してください。')
  if (!/^application\/json(?:\s*;|$)/i.test(req.headers['content-type'] ?? '')) {
    return fail(415, 'JSON形式で送信してください。')
  }

  let body
  try {
    body = await readJSON(req)
  } catch (error) {
    if (error instanceof RangeError) return fail(413, '送信するデータが大きすぎます。')
    return fail(400, '入力データを読み取れませんでした。')
  }
  const { sdp, notes = '' } = body ?? {}
  if (!audioSDP(sdp)) return fail(400, '音声の接続情報が無効です。再接続してください。')
  if (typeof notes !== 'string' || [...notes].length > 6000) return fail(400, 'メモは6000文字以内で入力してください。')

  try {
    const response = await fetch('https://api.openai.com/v1/realtime/calls', {
      method: 'POST',
      headers: { Authorization: 'Bearer ' + key, Accept: 'application/sdp' },
      body: offer(sdp, notes.trim()),
      redirect: 'error',
      signal: AbortSignal.timeout(25000)
    })
    if (response.ok) {
      const answer = await response.text()
      if (audioSDP(answer)) return send(200, { sdp: answer })
    } else {
      // Upstream messages may include connection data or credentials. Use only
      // known codes to select a user-facing error and never echo the body.
      const { error } = await response.json().catch(() => ({})) ?? {}
      const billing = ['insufficient_quota', 'billing_hard_limit_reached', 'billing_not_active']
      if (response.status === 402 || billing.includes(error?.code) || billing.includes(error?.type)) {
        return fail(402, 'OpenAI APIの残高と課金設定を確認してください。')
      }
      if (response.status === 429) return fail(429, '接続が集中しています。少し待ってから再度お試しください。')
      if (response.status === 401) return fail(502, 'サーバーのOpenAI APIキーを確認してください。')
      if (response.status === 403 || error?.code === 'model_not_found') {
        return fail(403, 'OpenAIの音声モデルとプロジェクトの利用権限を確認してください。')
      }
    }
  } catch (error) {
    if (error?.name === 'TimeoutError') return fail(504, '音声対話の接続がタイムアウトしました。再接続してください。')
  }
  return fail(502, '音声対話に接続できませんでした。時間をおいて再度お試しください。')
}
