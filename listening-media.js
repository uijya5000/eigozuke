// Safari shares one audio session across playback, voice capture and live calls.
// Only request playback for the continuous recording, never for speech or mic clips.
export function createListeningMedia(audio, browser = globalThis.navigator) {
  let enabled = false, request, route, state

  function acquire() {
    try {
      const session = browser?.audioSession
      const type = session?.type
      if (route || !type || type === 'playback' || type === 'play-and-record') return
      session.type = 'playback'
      route = { session, type }
    } catch { /* Older Safari can still play the audio element. */ }
  }

  function release() {
    request = undefined
    try {
      if (route?.session.type === 'playback') route.session.type = route.type
    } catch { /* Audio routing may have become unavailable. */ }
    route = undefined
  }

  function playbackState(value) {
    try {
      const media = browser?.mediaSession
      if (!media || (value !== 'playing' && (!state || media.playbackState !== state))) return
      media.playbackState = value
      state = value
    } catch { /* Playback state reporting is optional. */ }
  }

  function reset() {
    release()
    playbackState('none')
    state = undefined
  }

  function configure(listening, repeatAll) {
    enabled = listening
    // Safari may suspend JS before the ended handler can start the next loop.
    audio.loop = enabled && repeatAll
    if (!enabled) reset()
  }

  async function play() {
    if (!enabled) return audio.play()
    const token = request = {}
    acquire()
    // Start in the original user gesture, including on browsers without routing.
    try { await audio.play() }
    catch (error) {
      if (request === token) reset()
      throw error
    }
  }

  audio.addEventListener('playing', () => {
    if (!enabled || audio.paused) return
    acquire()
    playbackState('playing')
  })
  audio.addEventListener('pause', () => {
    // A queued pause for an old source can arrive after another lesson started.
    if (!enabled || !audio.paused) return
    release()
    playbackState('paused')
  })
  audio.addEventListener('error', () => { if (enabled && audio.error) reset() })
  audio.addEventListener('ended', () => { if (enabled && audio.ended) reset() })

  return { configure, play, reset }
}
