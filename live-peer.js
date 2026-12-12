const endpoint = new URL('./api/realtime', import.meta.url)
const unreadable = 'AIからの応答を読み取れませんでした。'
const disconnected = '音声通話が切れました。通信状況を確認して、もう一度お試しください。'
const unavailable = 'AIとの音声通話を開始できませんでした。通信状況を確認して、もう一度お試しください。'
const microphone = 'マイクを使用できません。接続とブラウザのマイクの許可を確認してください。'
const micEnded = 'マイクの入力が停止しました。通話やイヤホンの接続を確認して、もう一度お試しください。'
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
  NEWS_UNAVAILABLE: 'ニュースを取得できませんでした。少し待って再試行するか、テーマ指定で練習できます。',
  NEWS_EMPTY: '直近7日間に出典と日付を確認できる見出しがありません。短いキーワードに変えてください。',
  LESSON: '会話モードとテーマの入力内容を確認してください。',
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
export function createLivePeer({ audio, background = false, onEvent, onOpen, onNews, onError, onBlocked, onMicInterrupted }) {
  const abort = new AbortController()
  let peer, channel, mic, remote, timer, disconnectTimer, backgroundDeadline
  let sender, pendingMic, refreshing = false, interrupted = false, inputEnded = false
  let started = false, opened = false, closed = false, muted = false
  let playbackAttempt = 0
  let resolveClose
  const canceled = new Promise(resolve => { resolveClose = resolve })

  function stopTracks(stream) {
    for (const track of stream?.getTracks() ?? []) {
      track.onended = track.onmute = track.onunmute = null
      track.stop()
    }
  }

  function close() {
    if (closed) return
    closed = true
    clearTimeout(timer)
    clearDisconnect()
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
    stopTracks(pendingMic)
    pendingMic = null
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
    const enabled = !muted
    for (const track of mic?.getAudioTracks() ?? []) {
      if (!inputEnded && track.enabled !== enabled) track.enabled = enabled
    }
    checkMic()
  }

  function checkMic() {
    if (closed || !mic) return
    const track = mic.getAudioTracks()[0]
    if (!track || track.readyState === 'ended') inputEnded = true
    // Safari may deliver the ended event only after returning to the foreground.
    // Keep the remote side alive only if a manual replacement is possible.
    if (inputEnded && !(background && opened && channel?.readyState === 'open' && sender?.replaceTrack)) {
      return fail(micEnded, 'MIC')
    }
    const lost = !muted && (inputEnded || Boolean(track.muted && track.enabled))
    if (lost === interrupted) return
    interrupted = lost
    onMicInterrupted?.(lost)
  }

  function watchMic(stream) {
    inputEnded = false
    const track = stream.getAudioTracks()[0]
    track.onmute = track.onunmute = () => { if (stream === mic) checkMic() }
    track.onended = () => {
      if (closed || stream !== mic) return
      inputEnded = true
      checkMic()
    }
    mute(muted)
  }

  function requestMic() {
    return navigator.mediaDevices.getUserMedia({
      audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true },
      video: false,
    })
  }

  // Foreground recovery may resume the speaker, never request or enable a mic.
  function recover() {
    if (closed || !peer || globalThis.document?.hidden) return
    checkConnection()
    checkMic()
    if (!closed && remote && audio.srcObject === remote && audio.paused) void play()
  }

  // Only a separate user gesture may replace a still-interrupted microphone.
  async function refreshMic() {
    if (closed || !opened || refreshing || globalThis.document?.hidden ||
        navigator.userActivation?.isActive === false || !sender?.replaceTrack) return false
    checkMic()
    if (closed || muted || !interrupted) return false
    refreshing = true
    return Promise.race([replaceMic(), canceled])
  }

  async function replaceMic() {
    const previous = mic
    const oldTrack = previous.getAudioTracks()[0]
    try {
      const stream = await requestMic()
      const track = stream.getAudioTracks()[0]
      if (track === oldTrack) return false
      pendingMic = stream
      checkMic()
      if (closed || muted || !interrupted || globalThis.document?.hidden ||
          !track || track.readyState === 'ended') return false
      // Do not transmit before replaceTrack resolves and privacy is rechecked.
      track.enabled = false
      await sender.replaceTrack(track)
      if (closed) return false
      if (globalThis.document?.hidden || track.readyState === 'ended') {
        try { await sender.replaceTrack(inputEnded ? null : oldTrack) }
        catch { return fail(micEnded, 'MIC') }
        return false
      }
      mic = stream
      pendingMic = null
      stopTracks(previous)
      watchMic(stream)
      return !closed && !track.muted
    } catch {
      // A denied grant or rejected replacement leaves the existing call intact.
      return false
    } finally {
      stopTracks(pendingMic)
      pendingMic = null
      refreshing = false
    }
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

  function clearDisconnect() {
    clearTimeout(disconnectTimer)
    clearTimeout(backgroundDeadline)
    disconnectTimer = backgroundDeadline = undefined
  }

  function disconnectExpired() {
    clearDisconnect()
    const states = [peer.connectionState, peer.iceConnectionState]
    if (states.some(state => ['disconnected', 'failed', 'closed'].includes(state))) fail(disconnected)
  }

  function checkConnection() {
    if (closed) return
    const states = [peer.connectionState, peer.iceConnectionState]
    if (states.includes('failed') || states.includes('closed')) return fail(disconnected)
    if (!states.includes('disconnected')) return clearDisconnect()
    // Share a hard limit across ICE/peer callbacks and repeated visibility
    // changes. Returning to the foreground also starts the normal short grace.
    if (background && opened) {
      backgroundDeadline ??= setTimeout(disconnectExpired, 30000)
      if (globalThis.document?.hidden) {
        clearTimeout(disconnectTimer)
        disconnectTimer = undefined
        return
      }
    }
    disconnectTimer ??= setTimeout(() => {
      disconnectTimer = undefined
      if (backgroundDeadline !== undefined && globalThis.document?.hidden) return
      disconnectExpired()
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
    sender = peer.addTrack(mic.getAudioTracks()[0], mic)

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

  async function start({ password, notes = '', lesson }) {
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
      const stream = await requestMic()
      // Permission prompts cannot be aborted, so release late grants immediately.
      if (closed) {
        stopTracks(stream)
        return false
      }
      mic = stream
      clearTimeout(timer)
      timer = setTimeout(() => fail(messages.TIMEOUT, 'TIMEOUT'), lesson?.mode === 'news' ? 45000 : 35000)
      if (!mic.getAudioTracks().length) return fail(microphone, 'MIC')
      watchMic(mic)
      if (closed) return false
      setupPeer()
      const offer = await peer.createOffer()
      if (closed) return false
      await peer.setLocalDescription(offer)
      if (closed) return false
      const response = await fetch(endpoint, {
        method: 'POST', mode: 'same-origin', redirect: 'error', cache: 'no-store',
        signal: abort.signal,
        headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + encodeURIComponent(password) },
        body: JSON.stringify({ sdp: offer.sdp, notes, lesson }),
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
      if (lesson?.mode === 'news' && result.news) onNews?.(result.news)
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

  return { connect, send, close, mute, play, recover, refreshMic }
}
