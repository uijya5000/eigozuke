import { initMemoVoice } from './memo-voice.js'
import { canListen } from './meeting-voice.js'

const $ = id => document.getElementById(id)
const memoKey = 'eigo.memo.v1'
const preferenceKey = 'eigo.periodic.v1'
const endpoint = new URL('./api/coach', import.meta.url)
const message = (id, text) => { $(id).textContent = text }

export function createSetup(onChange) {
  let useAI = false, ready = false, probe
  const memo = initMemoVoice({
    textarea: $('minutes'), button: $('memoRecord'), status: $('recordStatus'),
    consent: $('memoConsent'), language: $('memoLanguage')
  })
  $('memoDetails').ontoggle = () => { if (!$('memoDetails').open) memo.stop() }
  if (!canListen()) {
    $('autoMic').disabled = true
    $('autoOption').hidden = $('meetingMic').hidden = $('stopHint').hidden = true
    message('voiceNote', 'この環境では文字入力で回答できます。')
  }
  try {
    const prefs = JSON.parse(localStorage.getItem(preferenceKey))
    for (const id of ['interval', 'goal']) {
      if ([...$(id).options].some(option => option.value === prefs?.[id])) $(id).value = prefs[id]
    }
    const saved = localStorage.getItem(memoKey)
    if (saved) {
      $('minutes').value = saved
      message('memoStatus', 'このブラウザに保存したメモを読み込みました。')
    }
  } catch { /* Works without storage. */ }

  $('saveMemo').onclick = () => {
    if (!$('minutes').value.trim()) return message('memoStatus', '保存するメモを入力してください。')
    try {
      localStorage.setItem(memoKey, $('minutes').value)
      message('memoStatus', 'このブラウザに保存しました。共有端末では使用後に消去してください。')
    } catch { message('memoStatus', '保存できません。メモを別の場所に控えてください。') }
  }
  $('minutes').oninput = () => message('memoStatus', '変更はまだ保存していません。')
  $('clearMemo').onclick = () => {
    memo.stop()
    $('minutes').value = ''
    try {
      localStorage.removeItem(memoKey)
      message('memoStatus', '入力欄と保存したメモを消去しました。')
    } catch { message('memoStatus', 'ブラウザ内のメモを消去できませんでした。') }
  }

  function resetAccess() {
    memo.stop()
    $('memoConsent').checked = $('allowAI').checked = false
    $('pass').value = ''
    $('memoDetails').open = false
  }

  async function select(ai) {
    probe?.abort()
    resetAccess()
    useAI = ai
    ready = false
    $('aiSetup').hidden = !ai
    $('localNote').hidden = ai
    $('aiAuth').hidden = true
    $('localSource').setAttribute('aria-pressed', !ai)
    $('aiSource').setAttribute('aria-pressed', ai)
    message('setupError', '')
    $('startSession').disabled = ai
    onChange(ai)
    if (!ai) return
    if (location.hostname.endsWith('.github.io')) {
      return message('aiStatus', 'AIで作問するには、Vercel版の eigozuke.vercel.app を開いてください。')
    }
    message('aiStatus', 'AIの設定を確認しています…')
    const controller = probe = new AbortController()
    const timeout = setTimeout(() => controller.abort(), 10000)
    try {
      const res = await fetch(endpoint, { cache: 'no-store', redirect: 'error', signal: controller.signal })
      if (!res.ok) throw new Error()
      const data = await res.json()
      if (controller !== probe || !useAI) return
      ready = data.configured === true
      $('aiAuth').hidden = !ready
      $('startSession').disabled = !ready
      message('aiStatus', ready ? 'AIが問題を作り、回答の意味を採点します。' :
        'AIは未設定です。Vercelで OPENAI_API_KEY と EIGOZUKE_PASSWORD を設定し、再デプロイしてください。「収録済みの会議」はすぐに使えます。')
    } catch {
      if (controller === probe && useAI) message('aiStatus', 'AIに接続できません。「AIで作問」を押すと再確認できます。収録済みの会議も使えます。')
    } finally { clearTimeout(timeout) }
  }
  $('aiSource').onclick = () => select(true)
  $('localSource').onclick = () => select(false)

  function read() {
    memo.stop()
    message('setupError', '')
    if (useAI && (!ready || !$('pass').value || !$('allowAI').checked)) {
      message('setupError', '練習用パスワードを入力し、送信内容を確認して同意してください。')
      return
    }
    if (useAI && /^sk-/.test($('pass').value)) {
      message('setupError', 'OpenAIのキーは入力しないでください。練習用パスワードを使います。')
      $('pass').value = ''
      return
    }
    const interval = $('interval').value, goal = $('goal').value
    try { localStorage.setItem(preferenceKey, JSON.stringify({ interval, goal })) } catch {}
    return { ai: useAI, goal: Number(goal), delay: Number(interval) * 1000, auto: canListen() && $('autoMic').checked }
  }
  return { read, resetAccess, stopMemo: memo.stop, isAI: () => useAI }
}

export async function requestCoach(body, controller) {
  const timeout = setTimeout(() => controller.abort(), 55000)
  try {
    const response = await fetch(endpoint, {
      method: 'POST', cache: 'no-store', redirect: 'error', signal: controller.signal,
      headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + encodeURIComponent($('pass').value) },
      body: JSON.stringify(body)
    })
    const result = await response.json()
    if (!response.ok) return { error: result.error || 'AIが応答しませんでした。' }
    return result
  } catch {
    return { error: 'AIと通信できませんでした。接続を確認して、もう一度お試しください。' }
  } finally { clearTimeout(timeout) }
}
