const afterEnglishMs = 600

// SpeechSynthesis provides no durations. Estimates drive the progress bar only.
// Speech always finishes before the next pause or line starts.
export function deviceTimings(phrases) {
  let cursor = 0
  return phrases.map(phrase => {
    const start = cursor / 1000
    const gap = Math.max(1, Math.ceil([...phrase.japanese].length / 6))
    const answer = gap + 3
    const english = Math.ceil(phrase.english.trim().split(/\s+/).length / 2.5)
    const repeat = answer + english + afterEnglishMs / 1000
    cursor += (answer + 2 * english) * 1000 + 2 * afterEnglishMs
    return { ...phrase, start, gap, answer, repeat, end: cursor / 1000 }
  })
}

function cuesFor(p) {
  const at = offset => Math.round((p.start + offset) * 1000)
  const end = Math.round(p.end * 1000)
  return [
    { start: at(0), end: at(p.gap), text: p.japanese, lang: 'ja-JP' },
    { start: at(p.gap), end: at(p.answer) },
    { start: at(p.answer), end: at(p.repeat) - afterEnglishMs, text: p.english, lang: 'en-US' },
    { start: at(p.repeat) - afterEnglishMs, end: at(p.repeat) },
    { start: at(p.repeat), end: end - afterEnglishMs, text: p.english, lang: 'en-US' },
    { start: end - afterEnglishMs, end }
  ]
}

export function devicePlayer(phrases, onFailure) {
  const cues = phrases.flatMap(cuesFor)
  const duration = cues.at(-1)?.end ?? 0
  const synthesis = globalThis.speechSynthesis
  let offset = 0, rate = 1, run, ticker, destroyed = false

  function position() {
    if (!run) return offset
    const elapsed = (performance.now() - run.started) * run.rate
    return Math.min(offset + elapsed, run.cue.end - (run.line ? 1 : 0))
  }

  function clearCue(interrupt) {
    if (!run) return
    const { timer, line } = run
    run = null
    clearTimeout(timer)
    if (line) {
      line.onend = line.onerror = null
      if (interrupt) synthesis.cancel?.()
    }
  }

  function next() {
    if (player.paused || destroyed || run) return
    if (document.hidden) return player.pause()
    const cue = cues.find(c => c.end > offset)
    if (!cue) {
      clearInterval(ticker)
      player.paused = true
      player.onended?.()
      return
    }
    const active = run = { cue, rate, started: performance.now() }
    function finish() {
      if (active !== run) return
      offset = cue.end
      clearCue(false)
      // Training can stop here, and repeat can seek before we speak again.
      player.ontimeupdate?.()
      next()
    }
    if (!cue.text) {
      active.timer = setTimeout(finish, (cue.end - offset) / rate)
      return
    }
    function fail(error) {
      if (active !== run) return
      player.pause()
      const blocked = error?.error === 'not-allowed' || error?.name === 'NotAllowedError'
      onFailure?.(blocked ? '読み上げが許可されませんでした。もう一度再生をタップしてください。'
        : 'この端末で読み上げができませんでした。画面の文章で練習できます。')
    }
    // Safari may require speak() during the tap. Seeking or resuming a
    // spoken line restarts that line, while pauses keep their remaining time.
    offset = cue.start
    try {
      const line = active.line = new SpeechSynthesisUtterance(cue.text)
      line.lang = cue.lang
      line.rate = rate
      line.onend = finish
      line.onerror = fail
      active.timer = setTimeout(fail, 60000)
      synthesis.speak(line)
    } catch (error) { fail(error) }
  }

  function seek(milliseconds) {
    clearCue(true)
    offset = Math.min(duration, Math.max(0, milliseconds))
    next()
  }

  const player = {
    readyState: 4, paused: true, seeking: false, error: null,
    onplay: null, onplaying: null, ontimeupdate: null, onpause: null, onended: null, onwaiting: null,
    get currentTime() { return position() / 1000 },
    set currentTime(time) {
      if (!Number.isFinite(time) || destroyed) return
      seek(Math.round(time * 1000))
    },
    get playbackRate() { return rate },
    set playbackRate(value) {
      if (!Number.isFinite(value) || value <= 0 || value === rate) return
      rate = value
      // A queued utterance has a fixed rate. Apply changes to the next cue.
      if (run && !run.line) seek(position())
    },
    async play() {
      if (destroyed || !player.paused || document.hidden) return
      if (!synthesis?.speak || !globalThis.SpeechSynthesisUtterance) {
        onFailure?.('この端末では読み上げを利用できません。画面の文章で練習できます。')
        return
      }
      if (offset >= duration) offset = 0
      player.paused = false
      ticker = setInterval(() => player.ontimeupdate?.(), 100)
      player.onplay?.()
      next()
      if (!player.paused) player.onplaying?.()
    },
    pause() {
      if (player.paused) return
      offset = position()
      player.paused = true
      clearInterval(ticker)
      clearCue(true)
      player.onpause?.()
    },
    destroy() {
      destroyed = true
      player.pause()
      document.removeEventListener('visibilitychange', visibility)
      globalThis.window?.removeEventListener('pagehide', player.pause)
    }
  }
  function visibility() { if (document.hidden) player.pause() }
  document.addEventListener('visibilitychange', visibility)
  globalThis.window?.addEventListener('pagehide', player.pause)
  return player
}
