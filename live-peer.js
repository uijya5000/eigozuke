const endpoint = new URL('./api/realtime', import.meta.url)
const unreadable = 'AIからの応答を読み取れませんでした。'
const disconnected = '音声通話が切れました。通信状況を確認して、もう一度お試しください。'
const unavailable = 'AIとの音声通話を開始できませんでした。通信状況を確認して、もう一度お試しください。'
const microphone = 'マイクを使用できません。接続とブラウザのマイクの許可を確認してください。'
const unsupported = 'このブラウザでは通話できません。HTTPSのページをSafariなどで開いてください。'
const apiErrors = {
  400: 'メモの長さと入力内容を確認してください。',
  401: '練習用パスワードを確認してください。',
  402: 'OpenAI APIの残高と課金設定を確認してください。',
  403: '音声モデルの利用権限と接続元を確認してください。',
  413: '会議メモを短くしてもう一度お試しください。',
  429: '接続が集中しています。時間をおいてお試しください。',
  502: 'AIとの接続に失敗しました。サーバーのAPI設定を確認してください。',
  503: '音声通話の設定を確認してください。',
  504: 'AIの応答がタイムアウトしました。もう一度お試しください。',
}

// One instance owns one call. Neither the password nor the SDP is persisted.
export function createLivePeer({ audio, onEvent, onOpen, onError, onBlocked }) {
  const abort = new AbortController()
  let peer, channel, mic, remote, timer
  let started = false, opened = false, closed = false, muted = false
  let playbackAttempt = 0
  let resolveClose
  const canceled = new Promise(resolve => { resolveClose = resolve })

  function stopTracks(stream) {
    for (const track of stream?.getTracks() ?? []) {
      track.onended = null
      track.stop()
    }
  }

  function close() {
    if (closed) return
    closed = true
    clearTimeout(timer)
    resolveClose(false)
    abort.abort()
    if (channel) {
      channel.onopen = channel.onmessage = channel.onclose = channel.onerror = null
      channel.close()
    }
    if (peer) {
      peer.ontrack = peer.onconnectionstatechange = peer.oniceconnectionstatechange = null
      peer.close()
    }
    stopTracks(mic)
    stopTracks(remote)
    if (audio.srcObject === remote || !audio.srcObject) {
      audio.pause()
      audio.srcObject = null
    }
  }

  function fail(message) {
    if (!closed) {
      close()
      onError(message)
    }
    return false
  }

  function mute(value) {
    if (closed) return
    muted = Boolean(value)
    for (const track of mic?.getAudioTracks() ?? []) track.enabled = !muted
  }

  async function play() {
    if (closed || !remote) return false
    const attempt = ++playbackAttempt
    try {
      await audio.play()
      return !closed && attempt === playbackAttempt
    } catch (error) {
      if (closed || attempt !== playbackAttempt) return false
      if (error.name === 'NotAllowedError' || error.name === 'AbortError') onBlocked()
      else fail('通話の音声を再生できませんでした。もう一度接続してください。')
      return false
    }
  }

  function send(event) {
    if (closed || channel?.readyState !== 'open') return false
    try {
      channel.send(JSON.stringify(event))
      return true
    } catch {
      fail(disconnected)
      return false
    }
  }

  function setupPeer() {
    peer = new RTCPeerConnection()
    const lost = state => ['failed', 'disconnected', 'closed'].includes(state)
    peer.onconnectionstatechange = peer.oniceconnectionstatechange = () => {
      if (lost(peer.connectionState) || lost(peer.iceConnectionState)) fail(disconnected)
    }
    peer.ontrack = ({ track, streams }) => {
      if (closed) return track.stop()
      if (track.kind !== 'audio') return
      track.onended = () => fail(disconnected)
      remote = streams?.[0] ?? new MediaStream([track])
      audio.srcObject = remote
      void play()
    }
    for (const track of mic.getAudioTracks()) {
      track.onended = () => fail(microphone)
      peer.addTrack(track, mic)
    }

    channel = peer.createDataChannel('oai-events', { ordered: true })
    channel.onerror = channel.onclose = () => fail(disconnected)
    channel.onopen = () => {
      if (closed || opened) return
      opened = true
      clearTimeout(timer)
      onOpen()
    }
    channel.onmessage = event => {
      if (closed) return
      let data
      try { data = JSON.parse(event.data) }
      catch { return fail(unreadable) }
      if (!data || typeof data !== 'object' || Array.isArray(data)) return fail(unreadable)
      onEvent(data)
    }
  }

  async function connect(options) {
    if (started || closed) return false
    started = true
    // A pending permission prompt may never resolve, even after close().
    return Promise.race([start(options), canceled])
  }

  async function start({ password, notes = '' }) {
    if (!globalThis.navigator?.mediaDevices?.getUserMedia || !globalThis.RTCPeerConnection) {
      fail(unsupported)
      return false
    }
    timer = setTimeout(() => fail('音声通話の接続がタイムアウトしました。'), 30000)
    try {
      // Prime the element inside the tap gesture. Some iPhones still require
      // another tap after the remote audio track arrives.
      audio.autoplay = true
      audio.playsInline = true
      audio.setAttribute?.('playsinline', '')
      audio.play()?.catch(() => {})
      const stream = await navigator.mediaDevices.getUserMedia({
        audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true },
        video: false,
      })
      // Permission prompts cannot be aborted, so release late grants immediately.
      if (closed) {
        stopTracks(stream)
        return false
      }
      mic = stream
      clearTimeout(timer)
      timer = setTimeout(() => fail('音声通話の接続がタイムアウトしました。'), 35000)
      if (!mic.getAudioTracks().length) return fail(microphone)
      mute(muted)
      setupPeer()
      const offer = await peer.createOffer()
      if (closed) return false
      await peer.setLocalDescription(offer)
      if (closed) return false
      const response = await fetch(endpoint, {
        method: 'POST', mode: 'same-origin', redirect: 'error', cache: 'no-store',
        signal: abort.signal,
        headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + encodeURIComponent(password) },
        body: JSON.stringify({ sdp: offer.sdp, notes }),
      })
      if (closed) return false
      if (!response.ok) return fail(apiErrors[response.status] ?? unavailable)
      const result = await response.json()
      if (closed) return false
      if (typeof result?.sdp !== 'string' || !result.sdp.trim() || result.error) return fail(unavailable)
      await peer.setRemoteDescription({ type: 'answer', sdp: result.sdp })
      return !closed
    } catch {
      fail(mic ? unavailable : microphone)
      return false
    }
  }

  return { connect, send, close, mute, play }
}
