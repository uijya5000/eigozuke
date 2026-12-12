const limit = 6000
const full = 'メモは6,000文字までです。短くしてから再開してください。'
const unavailable = '音声入力を利用できません。キーボードの音声入力か手入力をお使いください。'
const denied = 'ブラウザでマイクと音声認識の使用を許可してください。'
const errors = {
  'not-allowed': denied,
  'service-not-allowed': denied,
  'audio-capture': 'マイクを使えません。接続とアクセス許可を確認してください。',
  'no-speech': '声を聞き取れませんでした。もう一度お試しください。',
  'language-not-supported': '選択した言語で音声認識を利用できません。',
  network: '音声認識に接続できません。通信状況を確認してください。',
}

export function initMemoVoice({ textarea, button, status, consent, language }) {
  const Recognition = globalThis.SpeechRecognition ?? globalThis.webkitSpeechRecognition
  const label = button.querySelector('span') ?? button
  const idle = label.textContent
  let active, timer, finishing

  if (globalThis.isSecureContext === false || typeof Recognition !== 'function') {
    button.disabled = true
    status.textContent = unavailable
    return { stop() {} }
  }

  function reset(message) {
    const engine = active
    active = null
    clearTimeout(timer)
    if (engine) {
      engine.onstart = engine.onaudiostart = engine.onresult = engine.onerror = engine.onend = null
      try { engine.abort() } catch { /* Already closed. */ }
    }
    button.setAttribute('aria-pressed', 'false')
    button.disabled = language.disabled = finishing = false
    label.textContent = idle
    status.textContent = message
  }

  function stop() {
    if (active) reset('音声入力を停止しました。')
  }

  function append(text) {
    const memo = textarea.value
    const separator = memo && !memo.endsWith('\n') ? '\n' : ''
    const room = limit - memo.length - separator.length
    const part = text.slice(0, Math.max(0, room)).replace(/[\uD800-\uDBFF]$/, '')
    if (part) {
      textarea.value = memo + separator + part
      textarea.dispatchEvent(new Event('input', { bubbles: true }))
    }
    if (active && (text.length > room || textarea.value.length >= limit)) reset(full)
  }

  function start() {
    if (!consent.checked) {
      status.textContent = '参加者の許可と音声の送信について確認し、チェックを入れてください。'
      consent.focus()
      return
    }
    if (textarea.value.length >= limit) return reset(full)
    if (document.hidden) return
    try {
      const engine = new Recognition()
      active = engine
      engine.lang = language.value
      engine.continuous = true
      engine.interimResults = false
      button.setAttribute('aria-pressed', 'true')
      language.disabled = true
      label.textContent = '音声入力を停止'
      status.textContent = 'マイクの使用を確認しています…'
      timer = setTimeout(() => reset(unavailable), 15000)
      engine.onstart = engine.onaudiostart = () => {
        if (engine !== active || finishing) return
        clearTimeout(timer)
        status.textContent = '音声入力中です。話し終えたら停止してください。'
      }

      // The API returns a cumulative list. Only append newly finalized text.
      let committed = 0
      engine.onresult = ({ results, resultIndex }) => {
        if (engine !== active) return
        if (!consent.checked || document.hidden) return stop()
        for (let i = Math.max(resultIndex ?? 0, committed); i < results.length; i++) {
          if (engine !== active || !results[i].isFinal) break
          committed = i + 1
          const text = results[i][0]?.transcript.trim()
          if (text) append(text)
        }
      }
      engine.onerror = event => {
        if (engine === active) reset(errors[event.error] ?? unavailable)
      }
      engine.onend = () => {
        if (engine === active) reset('音声入力が終了しました。')
      }
      engine.start()
    } catch (error) {
      reset(error.name === 'NotAllowedError' ? denied : unavailable)
    }
  }

  button.setAttribute('aria-pressed', 'false')
  button.addEventListener('click', () => {
    if (!active) return start()
    // Manual finish allows the final sentence to arrive. Cancellation discards it.
    finishing = true
    button.disabled = true
    status.textContent = '最後の文を認識しています…'
    clearTimeout(timer)
    timer = setTimeout(stop, 3000)
    try { active.stop() } catch { stop() }
  })
  consent.addEventListener('change', () => { if (!consent.checked) stop() })
  document.addEventListener('visibilitychange', () => { if (document.hidden) stop() })
  window.addEventListener('pagehide', stop)
  return { stop }
}
