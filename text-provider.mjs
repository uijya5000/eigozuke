// Only server-side configuration decides which URL may receive each API key.
// Speech synthesis and realtime audio have their own OpenAI-only endpoints.
const providers = {
  kimi: {
    name: 'Kimi', url: 'https://api.moonshot.ai/v1/chat/completions',
    keyEnv: 'MOONSHOT_API_KEY', modelEnv: 'MOONSHOT_MODEL', model: 'kimi-k3.1-pro'
  },
  deepseek: {
    name: 'DeepSeek', url: 'https://api.deepseek.com/chat/completions',
    keyEnv: 'DEEPSEEK_API_KEY', modelEnv: 'DEEPSEEK_MODEL', model: 'deepseek-flash'
  },
  openai: {
    name: 'OpenAI', url: 'https://api.openai.com/v1/responses',
    keyEnv: 'OPENAI_API_KEY', modelEnv: 'OPENAI_MODEL', model: 'gpt-4.1-mini'
  }
}

export function textProvider() {
  const env = process.env
  const id = env.TEXT_PROVIDER?.trim().toLowerCase() ||
    (env.DEEPSEEK_API_KEY?.trim() ? 'deepseek' : env.MOONSHOT_API_KEY?.trim() ? 'kimi' : 'openai')
  if (!Object.hasOwn(providers, id)) return { config: { configured: false } }
  const spec = providers[id]
  const key = env[spec.keyEnv]?.trim()
  const model = env[spec.modelEnv]?.trim() || spec.model
  const password = env.EIGOZUKE_PASSWORD?.trim()
  // Never expose arbitrary environment values in a public configuration probe.
  if (id !== 'openai') {
    const prefix = id === 'kimi' ? /^(?:kimi|moonshot)-/i : /^deepseek-/i
    const secrets = [password, ...Object.values(providers).map(p => env[p.keyEnv]?.trim())]
    if (!prefix.test(model) || !/^[a-z0-9][a-z0-9._-]{1,70}$/i.test(model) || secrets.includes(model)) {
      return { config: { configured: false } }
    }
  }
  const config = { configured: Boolean(password && key) }
  if (id !== 'openai') Object.assign(config, {
    provider: id, model, audioConfigured: Boolean(password && env.OPENAI_API_KEY?.trim())
  })
  return { id, config, name: spec.name, url: spec.url, key, model }
}

// Old installed clients only obtained consent for OpenAI. A provider switch
// must not silently redirect a memo, answer, search, or subsequent grading.
export function providerMatches(req, provider) {
  return (req.headers['x-text-provider'] ?? 'openai') === provider.id
}

export const providerChanged = 'AIの送信先が変わりました。画面を開き直し、送信先を確認してください。'

function chatRequest(model, options) {
  const instructions = options.instructions +
    '\n以下のJSON Schemaを満たすJSONオブジェクトを1つだけ出力してください。' +
    'スキーマ自体、説明、Markdownは出力しないでください。\n' + JSON.stringify(options.text.format.schema)
  // Kimi K3 always reasons and counts those tokens against the output cap.
  const k3 = /^kimi-k3/i.test(model)
  return {
    model,
    ...(k3 ? { reasoning_effort: 'low' } : { thinking: { type: 'disabled' } }),
    messages: [{ role: 'system', content: instructions }, { role: 'user', content: options.input }],
    max_tokens: options.max_output_tokens + (k3 ? 2048 : 0),
    response_format: { type: 'json_object' }
  }
}

const billingCodes = new Set(['insufficient_quota', 'billing_hard_limit_reached', 'billing_not_active', 'insufficient_balance'])
const fail = (status, code, error) => ({ status, code, error })

// Local messages only. An upstream error or malformed answer can contain
// private input and must not be echoed, logged, or retried at another provider.
function failure(name, status, problem, search) {
  if (status === 402 || billingCodes.has(problem?.code) || billingCodes.has(problem?.type)) {
    return fail(402, 'BILLING', name + ' APIの残高と課金設定を確認してください。')
  }
  if (status === 429) return fail(429, 'LIMIT', '利用が集中しています。少し待ってから再度お試しください。')
  if (status === 401 || problem?.code === 'invalid_api_key') return fail(502, 'API_KEY', 'サーバーの' + name + ' APIキーを確認してください。')
  if (status === 403 || status === 404 || problem?.code === 'model_not_found') return fail(403, 'MODEL', name + 'のモデルと利用権限を確認してください。')
  if (status === 400 && search) return fail(502, 'SEARCH', 'ウェブ検索を開始できません。テーマのみで作成するか、モデルの設定を確認してください。')
  return fail(502, 'PROVIDER', 'AIから結果を取得できませんでした。時間をおいて再度お試しください。')
}

export async function requestText(provider, options, signal) {
  const { id, name, key, model, url } = provider
  const openai = id === 'openai'
  // Only the Responses API path accepts an integrated web-search request.
  if (!openai && options.tools) return fail(400, 'SEARCH', 'このAIでのWeb検索には対応していません。')
  const payload = openai ? { model, store: false, ...options } : chatRequest(model, options)
  try {
    signal.throwIfAborted()
    const response = await fetch(url, {
      method: 'POST', signal, redirect: 'error',
      headers: { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' },
      body: JSON.stringify(payload)
    })
    const data = await response.json().catch(() => null)
    signal.throwIfAborted()
    if (!response.ok) return failure(name, response.status, data?.error, options.tools)
    let text
    if (openai) {
      if (data?.status !== 'completed' || !Array.isArray(data.output)) return failure(name, response.status, data?.error)
      if (options.tools) return { output: data.output }
      const message = data.output.find(item => item.type === 'message')
      text = message?.content?.find(part => part.type === 'output_text')?.text
    } else {
      const choice = data?.choices?.[0]
      if (choice?.finish_reason === 'stop' && !choice.message?.refusal) text = choice.message?.content
    }
    if (typeof text === 'string') {
      // Accept one fenced JSON object but never extract fragments from prose.
      const fenced = !openai && /^```(?:json)?\s*([\s\S]*?)\s*```$/i.exec(text.trim())
      try { return { result: JSON.parse(fenced ? fenced[1] : text) } } catch { /* Reject truncated or non-JSON replies. */ }
    }
    return fail(502, 'RESULT', 'AIの回答を読み取れませんでした。問題数を減らしてお試しください。')
  } catch (error) {
    if (signal.aborted || error?.name === 'TimeoutError') return fail(504, 'TIMEOUT', 'AIの応答がタイムアウトしました。問題数を減らしてお試しください。')
    return fail(502, 'NETWORK', name + 'に接続できませんでした。時間をおいて再度お試しください。')
  }
}
