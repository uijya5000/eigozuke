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
  let closed = false, previousType, previousMetadata, metadata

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

    // Safari's setMicrophoneActive changes capture for the page. Re-enabling
    // it requires a visible document and a user gesture. Leave capture to WebRTC.
    for (const name of ['hangup', 'togglemicrophone', 'stop']) {
      optional(() => {
        media.setActionHandler(name, () => {
          if (closed) return
          if (name === 'togglemicrophone') toggleMute?.()
          else hangup?.(name)
        })
        controls.push(name)
      })
    }
  }

  function close() {
    if (closed) return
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
  return { close }
}
