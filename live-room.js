import { createLivePeer } from './live-peer.js'
import { createDialogue } from './live-dialogue.js'

const $ = id => document.getElementById(id)
const say = (id, value) => { $(id).textContent = value }
const time = seconds => Math.floor(seconds / 60) + ':' + String(seconds % 60).padStart(2, '0')
const states = {
  connecting: 'マイクと接続を確認中…',
  thinking: 'AIが考えています',
  listening: 'あなたの番です',
  user: '聞いています',
  speaking: 'AIが話しています',
  waiting: '次の質問までミュート中'
}

export function openLiveRoom({ goal, delay, password, notes }, onCorrect, onFinish) {
  let state = 'connecting', closed = false, muted = false, blocked = false, until = 0
  let stateSince = Date.now(), lastTick = stateSince, elapsed = 0, connected = false, summary = '', idleSince, reminders = 0
  const peer = createLivePeer({
    audio: $('liveAudio'),
    onOpen() {
      connected = true
      lastTick = Date.now()
      dialogue.start()
    },
    onEvent: event => dialogue.handle(event),
    onError: (message, code) => end('error', message, code),
    onBlocked() {
      blocked = true
      $('livePlay').hidden = false
      display()
    }
  })

  function display() {
    const silent = muted || blocked || until !== 0
    peer.mute(silent)
    $('liveRoom').dataset.state = silent ? 'muted' : state
    $('liveMute').setAttribute('aria-pressed', muted)
    $('liveMute').disabled = blocked || !connected || until !== 0
    $('liveMute').hidden = until > 0
    $('liveMute').querySelector('span').textContent = muted ? 'ミュートを解除' : 'マイクをミュート'
    $('liveNext').hidden = until <= 0
    $('liveHelp').hidden = silent
    const remaining = Math.max(0, Math.ceil((until - Date.now()) / 1000))
    say('liveStatus', blocked ? '音声の再生を許可してください' :
      until > 0 ? 'ミュート中 · 次の質問まで ' + time(remaining) :
      muted ? 'マイクはミュート中です' : states[state])
  }

  function updateCount(count) {
    say('liveCount', count + ' / ' + goal)
    $('liveProgress').max = goal
    $('liveProgress').value = count
  }

  const dialogue = createDialogue({
    goal, delay, send: peer.send,
    onLine(who, line) {
      if (who === 'user') $('userCaption').hidden = false
      say(who === 'user' ? 'userLine' : 'aiLine', line)
    },
    onGrade({ count, correct, feedback, example }) {
      updateCount(count)
      if (correct) onCorrect()
      $('liveTip').hidden = false
      $('liveTip').classList.toggle('correct', correct)
      say('liveVerdict', correct ? '正解！' : 'もう一度')
      say('liveFeedback', feedback)
      say('liveExample', example)
      summary = feedback + '\n' + example
    },
    onState(value) {
      stateSince = Date.now()
      state = value
      if (state === 'user') reminders = 0
      idleSince = state === 'listening' ? Date.now() : null
      display()
    },
    onBreak(timestamp) {
      until = timestamp
      display()
    },
    onFinish: end
  })

  function close() {
    if (closed) return
    closed = true
    clearInterval(timer)
    dialogue.close()
    peer.close()
    $('liveMute').onclick = $('liveStop').onclick = $('liveNext').onclick = $('livePlay').onclick = null
    for (const id of ['userLine','aiLine','liveFeedback','liveExample']) say(id, '')
  }

  function end(reason, error, code) {
    if (closed) return
    close()
    onFinish(reason, reason === 'done' ? summary : error, code)
  }

  const timer = setInterval(() => {
    if (!connected) return
    const now = Date.now()
    if (until <= 0) elapsed += now - lastTick
    lastTick = now
    say('liveTime', time(Math.floor(elapsed / 1000)))
    if (elapsed >= 600000) return end('ended', '会話が10分に達したため終了しました。続ける場合はもう一度開始してください。')
    if (state === 'thinking' && now - stateSince >= 35000) {
      return end('error', '応答がなかったため通話を終了しました。通信状況を確認してください。')
    }
    if (until > 0) display()
    if (muted || blocked) idleSince = null
    if (idleSince && now - idleSince >= 30000) {
      if (reminders >= 2) return end('ended', 'しばらく回答がなかったため通話を終了しました。')
      reminders++
      dialogue.repeat()
    }
  }, 500)

  $('liveMute').onclick = () => {
    muted = !muted
    if (!muted && state === 'listening') idleSince = Date.now()
    display()
  }
  $('liveStop').onclick = () => end('stopped')
  $('liveNext').onclick = dialogue.next
  $('livePlay').onclick = async () => {
    if (await peer.play() && !closed) {
      blocked = false
      $('livePlay').hidden = true
      display()
      if (state === 'listening') dialogue.repeat()
    }
  }
  $('livePlay').hidden = $('liveTip').hidden = $('userCaption').hidden = true
  say('liveTime', '0:00')
  say('aiLine', '接続するとAIから質問します。イヤホンの音量をご確認ください。')
  updateCount(0)
  display()
  void peer.connect({ password, notes })
  return { close }
}
