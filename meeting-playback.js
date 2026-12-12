const blocked = '自動再生できませんでした。英文をタップして再生してください。'
const unavailable = 'この端末では読み上げを利用できません。画面の文章で練習できます。'
const failed = '音声を再生できませんでした。画面の文章で練習できます。'
const timeout = '音声の再生が完了しませんでした。英文をタップして再生し直してください。'

export function createPlayback(audio, status) {
  let current

  function cancel() {
    current?.stop()
    status.textContent = ''
  }

  function play(scene, kind, onFinish) {
    cancel()
    const run = { stop }
    current = run
    const utterances = []
    const timer = setTimeout(() => finish(timeout), scene.id ? 15000 : 30000)
    let synthesis

    function stop(interrupt = true) {
      current = undefined
      clearTimeout(timer)
      if (scene.id) {
        audio.onended = audio.onerror = null
        if (interrupt) audio.pause()
      } else {
        for (const line of utterances) line.onend = line.onerror = null
        if (interrupt && utterances.length) synthesis.cancel?.()
      }
    }

    function finish(message = '') {
      if (current !== run) return
      stop(Boolean(message))
      status.textContent = message
      onFinish?.(!message)
    }

    function fail(error) {
      const code = error?.error ?? error?.name
      if (code === 'NotAllowedError' || code === 'not-allowed') return finish(blocked)
      finish(scene.id ? failed : unavailable)
    }

    // Do not await a promise or a voiceschanged event before playback. Safari
    // can require the original tap for both play() and speech queue insertion.
    try {
      if (scene.id) {
        audio.src = `meeting-audio/${scene.id}-${kind}.m4a`
        // An event queued by an earlier source can reach this same element.
        audio.onended = () => { if (audio.ended !== false) finish() }
        audio.onerror = () => { if (audio.error !== null) finish(failed) }
        audio.play()?.catch(fail)
        return
      }

      synthesis = globalThis.speechSynthesis
      if (!synthesis?.speak || !globalThis.SpeechSynthesisUtterance) return finish(unavailable)
      const lines = kind === 'question'
        ? [['ja-JP', scene.task], ['en-US', scene.prompt]]
        : [['en-US', kind === 'example' ? scene.english : scene.reply]]

      let remaining = lines.length
      for (const [lang, text] of lines) {
        if (current !== run) return
        if (!text?.trim()) return finish(unavailable)
        const line = new SpeechSynthesisUtterance(text)
        line.lang = lang
        line.onerror = fail
        line.onend = () => {
          if (current !== run || !line.onend) return
          line.onend = line.onerror = null
          if (--remaining === 0) finish()
        }
        utterances.push(line)
        synthesis.speak(line)
      }
    } catch (error) {
      fail(error)
    }
  }

  return { play, cancel }
}
