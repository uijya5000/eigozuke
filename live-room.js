import { lessonName, renderNews } from './live-lessons.js'
import { createLivePeer } from './live-peer.js'
import { createDialogue } from './live-dialogue.js'
import { beginLiveMedia } from './live-media.js'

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
const activeLimit = 600000

export function openLiveRoom({ goal, delay, password, notes, lesson, background, progress }, onCorrect, onFinish) {
  let state = 'connecting', closed = false, blocked = false, interrupted = false, until = 0
  let stateSince = Date.now(), lastTick = stateSince, connected = false, summary = '', idleSince, reminders = 0
  let elapsed = progress?.elapsed ?? 0, count = progress?.count ?? 0, muted = progress?.muted ?? false
  let prompt = progress?.prompt ?? ''
  const media = beginLiveMedia({
    hangup: action => end('stopped', action === 'hangup' ?
      '端末から通話終了の指示が届きました。' : '端末から再生停止の指示が届いたため、通話を終了しました。'),
    toggleMute: () => $('liveMute').click()
  })
  const peer = createLivePeer({
    background, audio: $('liveAudio'),
    onNews(news) {
      renderNews($('liveArticles'), news)
      $('sessionNews').hidden = false
    },
    onOpen() {
      connected = true
      say('liveBackgroundState', background ? 'バックグラウンド通話を許可中' : '画面を離れると終了します')
      lastTick = Date.now()
      dialogue.start()
    },
    onEvent(event) {
      if (accountTime()) dialogue.handle(event)
    },
    onError: (message, code) => end('error', message, code),
    onBlocked() {
      blocked = true
      $('livePlay').hidden = false
      display()
    },
    onMicInterrupted(value) {
      interrupted = value
      if (state === 'listening') idleSince = value ? null : Date.now()
      display()
    }
  })

  function display() {
    if (closed) return
    // An OS interruption does not change the learner's mute preference.
    const silent = muted || blocked || until !== 0
    peer.mute(silent)
    if (closed) return
    $('liveRoom').dataset.state = silent || interrupted ? 'muted' : state
    $('liveMute').setAttribute('aria-pressed', muted)
    $('liveMute').disabled = blocked || !connected || until !== 0
    $('liveMute').hidden = until > 0
    $('liveMute').querySelector('span').textContent = muted ? 'ミュートを解除' : 'マイクをミュート'
    $('liveNext').hidden = until <= 0
    $('liveRestoreMic').hidden = !connected || !interrupted || silent
    $('liveHelp').hidden = silent || interrupted
    const remaining = Math.max(0, Math.ceil((until - Date.now()) / 1000))
    say('liveStatus', blocked ? '音声の再生を許可してください' :
      until > 0 ? 'ミュート中 · 次の質問まで ' + time(remaining) :
      muted ? 'マイクはミュート中です' :
      interrupted ? '端末がマイクを一時停止しました' : states[state])
  }

  function updateCount(value) {
    count = value
    say('liveCount', count + ' / ' + goal)
    $('liveProgress').max = goal
    $('liveProgress').value = count
  }

  // iOS can suspend timers. Charge elapsed time once, excluding scheduled
  // breaks, before accepting queued work from a returning or hidden tab.
  function accountTime(now = Date.now()) {
    if (closed) return false
    if (!connected) return true
    elapsed += Math.max(0, now - Math.max(lastTick, until))
    lastTick = now
    if (elapsed < activeLimit) return true
    end('ended', '会話が10分に達したため終了しました。続ける場合はもう一度開始してください。')
    return false
  }

  const dialogue = createDialogue({
    goal, delay, progress,
    send: event => accountTime() && peer.send(event),
    onLine(who, line) {
      if (who === 'user') $('userCaption').hidden = false
      else if (!until) prompt = line.slice(0, 600)
      say(who === 'user' ? 'userLine' : 'aiLine', line)
    },
    onGrade({ count, correct, feedback, example }) {
      updateCount(count)
      if (correct) {
        prompt = ''
        onCorrect()
      }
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
      if (!accountTime()) return
      until = timestamp
      display()
    },
    onFinish(reason, text, code) {
      end(reason, reason === 'stopped' ? '音声から終了の合図を認識し、通話を終了しました。' : text, code)
    }
  })

  function close() {
    if (closed) return
    closed = true
    clearInterval(timer)
    dialogue.close()
    peer.close()
    media.close()
    $('liveMute').onclick = $('liveStop').onclick = $('liveNext').onclick = $('livePlay').onclick = $('liveRestoreMic').onclick = null
    for (const id of ['userLine','aiLine','liveFeedback','liveExample']) say(id, '')
  }

  function end(reason, error, code) {
    if (closed) return
    close()
    // A transport loss during the final goodbye must not charge for another lesson.
    if (reason === 'error' && count >= goal) reason = 'done'
    const checkpoint = reason === 'error' && background && (connected || progress)
      ? { count, muted, elapsed, prompt } : undefined
    onFinish(reason, reason === 'done' ? summary : error, code, checkpoint)
  }

  function tick() {
    if (!connected) return
    const now = Date.now()
    const suspended = now - lastTick > 5000
    if (!accountTime(now)) return
    say('liveTime', time(Math.floor(elapsed / 1000)))
    // Give queued speech events a chance to arrive after timer suspension.
    if (suspended && !document.hidden) {
      stateSince = now
      if (idleSince) idleSince = now
    }
    if (state === 'thinking' && now - stateSince >= 35000) {
      return end('error', '応答がなかったため通話を終了しました。通信状況を確認してください。')
    }
    if (until > 0) display()
    if (muted || blocked || interrupted) idleSince = null
    if (idleSince && now - idleSince >= 30000) {
      if (reminders >= 2) return end('ended', 'しばらく回答がなかったため通話を終了しました。')
      reminders++
      dialogue.repeat()
    }
  }
  const timer = setInterval(tick, 500)

  function recover() {
    if (closed || document.hidden) return
    tick()
    if (!closed && !blocked) peer.recover()
  }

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
  $('liveRestoreMic').onclick = async () => {
    $('liveRestoreMic').disabled = true
    const restored = await peer.refreshMic()
    if (closed) return
    $('liveRestoreMic').disabled = false
    if (!restored && interrupted) {
      say('liveStatus', 'マイクを再開できません。他の通話やSafariの許可を確認してください。')
    }
  }
  $('liveRestoreMic').disabled = false
  $('livePlay').hidden = $('liveTip').hidden = $('userCaption').hidden = true
  say('lessonTitle', lessonName(lesson))
  $('sessionNews').hidden = true
  $('sessionNews').open = false
  $('liveArticles').replaceChildren()
  say('liveBackgroundState', '接続が完了するまでこの画面でお待ちください')
  say('liveTime', time(Math.floor(elapsed / 1000)))
  say('aiLine', prompt || (lesson.mode === 'news' ? 'ニュースを確認しています。AIが見出しを英語で紹介し、あなたの意見を聞きます。' :
    '接続するとAIから質問します。イヤホンの音量をご確認ください。'))
  updateCount(count)
  display()
  void peer.connect({ password, notes, lesson })
  return {
    close, recover,
    // A browser history snapshot cannot keep WebRTC running. Close the media
    // immediately and offer a new call only when the learner explicitly asks.
    suspend() {
      if (!accountTime()) return
      end('error', 'ブラウザがページを一時退避したため、通話とマイクを停止しました。', 'PAGEHIDE')
    },
    // Never include the question, audio, meeting notes or credentials here.
    snapshot() {
      const total = elapsed + Math.max(0, Date.now() - Math.max(lastTick, until))
      if (!connected || count >= goal || total >= activeLimit) return
      return { count, goal, muted, elapsed: total, delay }
    }
  }
}
