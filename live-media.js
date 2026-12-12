// Safari and other browsers support different subsets of the call controls.
function optional(action) {
  try { return action() } catch { /* WebRTC works without system controls. */ }
}

// A page has a single audio session and a single set of media action handlers.
let releaseCurrent

export function beginLiveMedia({ hangup, toggleMute }) {
  releaseCurrent?.()
  const audio = optional(() => globalThis.navigator?.audioSession)
  const media = optional(() => globalThis.navigator?.mediaSession)
  const controls = []
  let closed = false, micActive, previousType, previousMetadata, metadata

  optional(() => {
    const type = audio?.type
    if (typeof type !== 'string' || type === 'play-and-record') return
    audio.type = 'play-and-record'
    previousType = type
  })

  if (media) {
    optional(() => {
      previousMetadata = media.metadata
      metadata = new MediaMetadata({ title: 'AI英会話', artist: 'えいご漬け' })
      media.metadata = metadata
    })

    for (const [name, callback] of [['hangup', hangup], ['togglemicrophone', toggleMute], ['stop', hangup]]) {
      optional(() => {
        media.setActionHandler(name, () => { if (!closed) callback?.() })
        controls.push(name)
      })
    }
  }

  // Reflect the WebRTC track state. Only the room can change the microphone.
  function setMic(active) {
    if (closed || active === micActive) return
    micActive = active
    optional(() => media?.setMicrophoneActive?.(active)?.catch(() => {}))
  }

  function close() {
    if (closed) return
    if (micActive) setMic(false)
    closed = true
    releaseCurrent = undefined
    for (const name of controls) optional(() => media.setActionHandler(name, null))
    optional(() => {
      if (metadata && media.metadata === metadata) media.metadata = previousMetadata
    })
    optional(() => {
      if (previousType !== undefined && audio.type === 'play-and-record') audio.type = previousType
    })
  }

  releaseCurrent = close
  return { setMic, close }
}
