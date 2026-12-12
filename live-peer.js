const endpoint = new URL('./api/realtime', import.meta.url)
const unreadable = 'AIからの応答を読み取れませんでした。'
const disconnected = '音声通話が切れました。通信状況を確認して、もう一度お試しください。'
const unavailable = 'AIとの音声通話を開始できませんでした。通信状況を確認して、もう一度お試しください。'
const microphone = 'マイクを使用できません。接続とブラウザのマイクの許可を確認してください。'
const unsupported = 'このブラウザでは通話できません。HTTPSのページをSafariなどで開いてください。'
// Never display untrusted upstream content, even if an old deployment
// responds with a plain error or a proxy substitutes its own response.
const messages = {
  PASSWORD: 'Vercelの EIGOZUKE_PASSWORD に設定した練習用パスワードを入力してください。',
  API_KEY: '練習用パスワードの確認は完了しました。Vercelの OPENAI_API_KEY が有効か確認してください。',
  BILLING: '練習用パスワードの確認は完了しました。OpenAIのAPI利用枠を確認してください。',
  MODEL: 'OpenAIの音声モデルをこのプロジェクトで使えるか確認してください。',
  LIMIT: '現在、接続が集中しています。少し待ってから再度お試しください。',
  CONFIG: 'Vercelで音声通話の設定を確認してください。',
  SETTINGS: 'OpenAIが通話の設定を受け付けませんでした。音声モデルと設定を確認してください。',
  REQUEST: '入力内容を確認してください。会議メモは6,000文字までです。',
  SDP: '端末とAIの間で音声の接続情報を交換できませんでした。再接続してください。',
  TIMEOUT: 'AIの応答がタイムアウトしました。通信状況を確認して再接続してください。',
  ORIGIN: '公開サイトをSafariで直接開いてください。',
  NETWORK: '音声サービスに接続できません。ネットワークを確認して再接続してください。',
  PROVIDER: '音声サービスから正常な応答がありませんでした。時間をおいて再接続してください。',
}
const statusCodes = { 400: 'REQUEST', 401: 'PASSWORD', 402: 'BILLING', 403: 'MODEL', 413: 'REQUEST',
  429: 'LIMIT', 502: 'PROVIDER', 503: 'CONFIG', 504: 'TIMEOUT' }

// One instance owns one call. Neither the password nor the SDP is persisted.
export function createLivePeer({ audio, onEvent, onOpen, onError, onBlocked }) {
  const abort = new AbortController()
  let peer, channel, mic, remote, timer, disconnectTimer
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
    clearTimeout(disconnectTimer)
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

  function fail(message, code = 'CONNECTION') {
    if (!closed) {
      close()
      onError(message, code)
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
      else fail('通話の音声を再生できませんでした。もう一度接続してください。', 'PLAYBACK')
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

  function checkConnection() {
    if (closed) return
    const states = [peer.connectionState, peer.iceConnectionState]
    if (states.includes('failed') || states.includes('closed')) return fail(disconnected)
    if (!states.includes('disconnected')) {
      clearTimeout(disconnectTimer)
      disconnectTimer = undefined
      return
    }
    // A Wi-Fi/cellular handoff may briefly affect both states. Share one deadline.
    disconnectTimer ??= setTimeout(() => {
      const current = [peer.connectionState, peer.iceConnectionState]
      disconnectTimer = undefined
      if (current.some(state => ['disconnected', 'failed', 'closed'].includes(state))) fail(disconnected)
    }, 5000)
  }

  function setupPeer() {
    peer = new RTCPeerConnection()
    peer.onconnectionstatechange = peer.oniceconnectionstatechange = checkConnection
    peer.ontrack = ({ track, streams }) => {
      if (closed) return track.stop()
      if (track.kind !== 'audio') return
      track.onended = () => fail(disconnected)
      remote = streams?.[0] ?? new MediaStream([track])
      audio.srcObject = remote
      void play()
    }
    for (const track of mic.getAudioTracks()) {
      track.onended = () => fail('マイクの入力が停止しました。通話やイヤホンの接続を確認して、もう一度お試しください。', 'MIC')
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
      fail(unsupported, 'BROWSER')
      return false
    }
    timer = setTimeout(() => fail('マイクの許可を確認できませんでした。Safariでマイクの使用を許可してください。', 'MIC'), 30000)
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
      timer = setTimeout(() => fail(messages.TIMEOUT, 'TIMEOUT'), 35000)
      if (!mic.getAudioTracks().length) return fail(microphone, 'MIC')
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
      if (!response.ok) {
        let code = statusCodes[response.status] || 'PROVIDER'
        try {
          const data = await response.json()
          if (typeof data?.code === 'string' && Object.hasOwn(messages, data.code)) code = data.code
        } catch { /* Keep the safe HTTP fallback. */ }
        return fail(messages[code], code)
      }
      const result = await response.json()
      if (closed) return false
      if (typeof result?.sdp !== 'string' || !result.sdp.trim() || result.error) return fail(unavailable)
      await peer.setRemoteDescription({ type: 'answer', sdp: result.sdp })
      return !closed
    } catch (error) {
      if (mic) return fail(unavailable)
      if (error?.name === 'NotAllowedError') {
        return fail('Safariのページメニューから「Webサイトの設定」を開き、マイクを「許可」にして再接続してください。', 'MIC')
      }
      return fail(microphone, 'MIC')
    }
  }

  return { connect, send, close, mute, play }
}
