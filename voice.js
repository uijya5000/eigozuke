function normalize(text) {
  return text.normalize('NFKC').toLowerCase()
    .replace(/['’ʼ]/gu, '')
    .replace(/[^\p{L}\p{N}]+/gu, ' ').trim()
}

export function matches(text, phrase) {
  const answer = normalize(text)
  return answer !== '' && [phrase.english, ...(phrase.alternatives ?? [])]
    .some(example => answer === normalize(example))
}

function speechAPI() {
  if (globalThis.isSecureContext === false) return undefined
  return globalThis.SpeechRecognition ?? globalThis.webkitSpeechRecognition
}

export function voiceAvailable() {
  return typeof speechAPI() === 'function'
}

const noSpeech = '声を聞き取れませんでした。もう一度お試しください。'
const unavailable = '音声認識を利用できません。文字で回答できます。'
const denied = 'マイクと音声認識の使用を許可するか、文字で回答してください。'
const errors = {
  'no-speech': noSpeech,
  'not-allowed': denied,
  'service-not-allowed': denied,
  'audio-capture': 'マイクを使えません。接続とアクセス許可を確認してください。',
  'network': '音声認識に接続できません。通信状況を確認してください。',
  'language-not-supported': 'この端末では英語の音声認識を利用できません。',
}

// Call from the tap handler. Some browsers require a fresh gesture for every start.
export function recognize({ onStart, onEnd }) {
  let recognition, timer, started
  let latency = null
  let finished = false
  const page = globalThis.document

  function finish(error, text = '', canceled = false) {
    if (finished) return
    finished = true
    clearTimeout(timer)
    page?.removeEventListener('visibilitychange', checkVisibility)
    if (recognition) {
      recognition.onstart = recognition.onaudiostart = recognition.onspeechstart = null
      recognition.onresult = recognition.onerror = recognition.onend = null
      try { recognition.abort() } catch { /* Already inactive. */ }
    }
    if (!canceled) onEnd({ text, latency: error ? null : latency, error })
  }

  function checkVisibility() {
    if (page.hidden) finish('画面を離れたため、音声認識を終了しました。')
  }

  function begin() {
    if (finished || started !== undefined) return
    started = performance.now()
    clearTimeout(timer)
    timer = setTimeout(() => {
      // Stop capture, leaving a short window for the service's final result.
      timer = setTimeout(() => finish(noSpeech), 3000)
      try { recognition.stop() } catch { finish(unavailable) }
    }, 6000)
    onStart()
  }

  try {
    const Recognition = speechAPI()
    recognition = new Recognition()
    recognition.lang = 'en-US'
    recognition.continuous = false
    recognition.interimResults = false
    // WebKit versions differ in which start events they deliver.
    recognition.onstart = recognition.onaudiostart = begin
    recognition.onspeechstart = () => {
      if (started !== undefined && latency === null) {
        latency = (performance.now() - started) / 1000
      }
    }
    recognition.onresult = event => {
      const text = Array.from(event.results, result => result[0]?.transcript ?? '').join(' ').trim()
      if (text) finish('', text)
      else finish(noSpeech)
    }
    recognition.onerror = event => finish(errors[event.error] ?? unavailable)
    recognition.onend = () => finish(noSpeech)
    page?.addEventListener('visibilitychange', checkVisibility)
    timer = setTimeout(() => finish(unavailable), 15000)
    recognition.start()
  } catch (error) {
    // Let the caller receive the cancel function before reporting a startup error.
    queueMicrotask(() => finish(error.name === 'NotAllowedError' ? denied : unavailable))
  }

  return () => finish('', '', true)
}
