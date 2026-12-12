import { textService } from './provider-info.js'
import { createLessons } from './live-lessons.js'
import { initMemoVoice } from './memo-voice.js'
import { canListen } from './meeting-voice.js'

const $ = id => document.getElementById(id)
const memoKey = 'eigo.memo.v1'
const preferenceKey = 'eigo.periodic.v1'
const backgroundKey = 'eigo.live.background'
const endpoint = new URL('./api/coach', import.meta.url)
const message = (id, text) => { $(id).textContent = text }

export function createSetup(onChange) {
  let useAI = false, ready = false, live = false, probe, provider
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
    $('liveBackground').checked = localStorage.getItem(backgroundKey) !== 'off'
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

  const standardNote = $('firstNote').textContent

  const lessons = createLessons(() => {
    memo.stop()
    updateNotes()
    describeAudio()
  })
  function updateNotes() {
    const filled = Boolean($('minutes').value.trim())
    $('memoFields').hidden = live && (lessons.mode() !== 'meeting' || !$('liveNotes').open)
    if ($('memoFields').hidden) memo.stop()
    $('useNotesOption').hidden = !live || !filled || $('memoFields').hidden
    if ($('useNotesOption').hidden) $('useLiveNotes').checked = false
    message('liveNoteFlag', live && filled ? 'メモあり' : '')
  }
  $('liveNotes').ontoggle = updateNotes
  $('minutes').addEventListener('input', () => {
    $('useLiveNotes').checked = false
    updateNotes()
  })
  $('clearMemo').addEventListener('click', updateNotes)

  function describeAudio() {
    const background = $('liveBackground').checked
    message('backgroundHelp', background ?
      '画面を離れてもマイクとAPIの利用が続きます。iOSの制限で中断する場合があります。' :
      'ホーム画面への移動や画面ロックで通話を終了します。')
    const when = background ? 'ロック中や他のアプリの使用中も含め、' : ''
    const material = { daily: '場面', meeting: '選択した議事録', topic: 'テーマ', news: 'テーマとニュースの見出し' }[lessons.mode()]
    message('aiConsentText', live ? when + '通話音声、' + material + '、役割をOpenAIに送り、文字起こしと採点を行うことに同意します。' :
      provider ? '作問のためにメモを、採点のために問題と回答文を' + provider.name + 'へ送信し、API料金がかかることに同意します。' : '')
  }
  $('liveBackground').onchange = () => {
    $('allowAI').checked = false
    describeAudio()
    try { localStorage.setItem(backgroundKey, $('liveBackground').checked ? 'on' : 'off') } catch {}
  }

  function selectLive(value) {
    live = value
    $('coach').classList.toggle('live-mode', live)
    $('coach').setAttribute('aria-label', live ? 'AI英会話' : '会議英語の定期出題')
    for (const id of ['liveIntro','liveGuide','liveIntervalLabel','liveLimit','liveCover','liveBackgroundOption']) $(id).hidden = !live
    for (const id of ['regularIntro','sceneGuide','normalIntervalLabel','voiceNote','meetingCover']) $(id).hidden = live
    $('autoOption').hidden = live || !canListen()
    $('startSession').querySelector('span').textContent = live ? 'AIと会話を始める' : '定期出題を始める'
    $('startSession').querySelector('use').setAttribute('href', live ? '#microphone' : '#play')
    describeAudio()
    if (!live) message('firstNote', standardNote)
    select(live)
  }

  function resetAccess() {
    memo.stop()
    $('memoConsent').checked = $('allowAI').checked = false
    $('pass').value = ''
    $('memoDetails').open = false
    $('useLiveNotes').checked = false
    lessons.reset()
    lessons.show(live)
    updateNotes()
  }

  async function select(ai) {
    probe?.abort()
    resetAccess()
    provider = null
    useAI = ai
    ready = false
    $('aiSetup').hidden = !ai
    $('localNote').hidden = ai
    $('aiAuth').hidden = true
    $('aiStatus').classList.remove('ready')
    $('localSource').setAttribute('aria-pressed', !ai)
    $('aiSource').setAttribute('aria-pressed', ai)
    message('setupError', '')
    $('startSession').disabled = ai
    onChange(ai)
    if (!ai) return
    if (live && (!window.isSecureContext || !navigator.mediaDevices?.getUserMedia || !window.RTCPeerConnection)) {
      return message('aiStatus', 'この環境では音声通話を利用できません。SafariでHTTPSのページを開いてください。')
    }
    if (location.hostname.endsWith('.github.io')) {
      return message('aiStatus', 'AIを使うには、Vercel版の eigozuke.vercel.app を開いてください。')
    }
    message('aiStatus', 'AIの設定を確認しています…')
    const controller = probe = new AbortController()
    const timeout = setTimeout(() => controller.abort(), 10000)
    try {
      const res = await fetch(live ? new URL('./api/realtime', import.meta.url) : endpoint, { cache: 'no-store', redirect: 'error', signal: controller.signal })
      if (!res.ok) throw new Error()
      const data = await res.json()
      if (controller !== probe || !useAI) return
      if (!live && data.configured) {
        provider = textService(data)
        describeAudio()
      }
      ready = data.configured === true
      $('aiAuth').hidden = !ready
      $('aiStatus').classList.toggle('ready', ready)
      $('startSession').disabled = !ready
      message('aiStatus', ready ? (live ? '接続の準備ができました。' : '作問・採点　' + provider.label) :
        (live ? 'AI英会話にはVercelで OPENAI_API_KEY と EIGOZUKE_PASSWORD を設定してください。' :
          '作問用のAPIキーと練習用パスワードをVercelで設定してください。「収録済みの会議」はすぐに使えます。'))
    } catch {
      if (controller === probe && useAI) message('aiStatus', live ? '設定を確認できません。通信状況を確認してページを再読み込みしてください。' : 'AIに接続できません。「AIで作問」を押すと再確認できます。収録済みの会議も使えます。')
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
      message('setupError', 'APIキーは入力しないでください。練習用パスワードを使います。')
      $('pass').value = ''
      return
    }
    const interval = $('interval').value, goal = $('goal').value
    try { localStorage.setItem(preferenceKey, JSON.stringify({ interval, goal })) } catch {}
    if (live) {
      const lesson = lessons.read()
      if (!lesson) return
      const notes = lesson.mode === 'meeting' ? $('minutes').value.trim() : ''
      return { live, lesson, background: $('liveBackground').checked, goal: Number(goal), delay: Number($('liveInterval').value) * 1000, notes, password: $('pass').value }
    }
    return { ai: useAI, provider: provider?.id, goal: Number(goal), delay: Number(interval) * 1000, auto: canListen() && $('autoMic').checked }
  }
  return { read, selectLive, resetAccess, stopMemo: memo.stop, isAI: () => useAI }
}

export async function requestCoach(body, controller, provider) {
  const timeout = setTimeout(() => controller.abort(), 55000)
  try {
    const response = await fetch(endpoint, {
      method: 'POST', cache: 'no-store', redirect: 'error', signal: controller.signal,
      headers: { 'Content-Type': 'application/json', 'X-Text-Provider': provider, Authorization: 'Bearer ' + encodeURIComponent($('pass').value) },
      body: JSON.stringify(body)
    })
    const result = await response.json()
    if (!response.ok) return { error: result.error || 'AIが応答しませんでした。' }
    return result
  } catch {
    return { error: 'AIと通信できませんでした。接続を確認して、もう一度お試しください。' }
  } finally { clearTimeout(timeout) }
}
