import { openLiveRoom } from './live-room.js'
import { saveCheckpoint, takeCheckpoint } from './live-checkpoint.js'
import meetings from './meetings.js'
import { meetingMatches } from './meeting-match.js'
import { listen, stopRequested } from './meeting-voice.js'
import { createSetup, requestCoach } from './meeting-setup.js'
import { createPlayback } from './meeting-playback.js'

const $ = id => document.getElementById(id)
const say = (id, text) => { $(id).textContent = text }
const label = (id, text) => { $(id).querySelector('span').textContent = text }
const input = () => $('meetingInput')

function scenes(list, active = -1, completed = 0) {
  say('sceneHeading', list.length ? '会議のシーン' : 'AIで会議の練習')
  $('sceneList').replaceChildren(...list.map((scene, i) => {
    const row = document.createElement('li')
    const number = document.createElement('b')
    const name = document.createElement('span')
    number.textContent = i < completed ? '✓' : String(i + 1).padStart(2, '0')
    name.textContent = scene.topic
    row.append(number, name)
    if (i === active) row.className = 'active'
    else if (i < completed) row.className = 'done'
    return row
  }))
}

export function initCoach({ toast, onCorrect }) {
  const playback = createPlayback($('questionAudio'), $('audioStatus'))
  const setup = createSetup(ai => scenes(ai ? [] : localList()))
  let session, timer, cancelMic, request, wakeLock, liveRoom
  let retry, retryTimer, restored

  function notice(text = '') {
    say('liveNoticeText', text)
    $('liveNotice').hidden = !text
    $('liveDiscard').hidden = !restored
  }

  function discard() {
    restored = null
    notice()
  }
  $('liveDiscard').onclick = discard
  $('goal').addEventListener('change', discard)
  // Only on a new document. The original page can instead keep its WebRTC
  // session or offer the normal in-memory retry with the last question.
  const saved = takeCheckpoint()
  if (saved && new URL(location.href).searchParams.get('mode') === 'live') {
    restored = saved
    $('goal').value = saved.goal
    $('liveInterval').value = saved.delay / 1000
    notice('通話中にページが再読み込みされました（RELOAD）。正解 ' + saved.count + ' / ' + saved.goal +
      ' 問から再開できます。パスワードを入力し、もう一度音声の送信に同意してください。会話内容は保存していません。')
  }

  let next = 0
  try { next = meetings.findIndex(m => m.id === localStorage.getItem('eigo.nextScene')) } catch {}
  if (next < 0) next = 0
  const localList = () => meetings.slice(next).concat(meetings.slice(0, next))
  scenes(localList())

  async function keepAwake(active) {
    try {
      const lock = await navigator.wakeLock?.request('screen')
      if (active === session && !active.paused && !active.done && !wakeLock) wakeLock = lock
      else await lock?.release()
    } catch { /* Optional on iPhone and unavailable in low power mode. */ }
  }

  function view(id) {
    for (const section of ['sessionSetup', 'sessionLive', 'sessionDone', 'liveRoom', 'liveFailure']) $(section).hidden = section !== id
    if (!$('coach').hidden) window.scrollTo(0, 0)
  }

  function progress() {
    const { count, goal, list, waiting } = session
    say('progressCount', count + ' / ' + goal)
    $('meetingProgress').max = goal
    $('meetingProgress').value = count
    scenes(list, waiting ? -1 : count, count)
  }

  function message(text = '', style = '') {
    $('meetingResult').className = style
    say('meetingResult', text)
  }

  function busy(value) {
    for (const node of $('meetingForm').elements) node.disabled = value
    $('meetingMic').disabled = $('replay').disabled = $('modelAnswer').disabled = value
  }

  function clearActivity() {
    clearInterval(timer)
    say('countdown', '')
    playback.cancel()
    cancelMic?.()
    cancelMic = null
    $('meetingMic').classList.remove('active')
    label('meetingMic', '英語で答える')
  }

  function release() {
    liveRoom?.close()
    liveRoom = null
    clearActivity()
    request?.abort()
    request = null
    wakeLock?.release().catch(() => {})
    wakeLock = null
    busy(false)
  }

  function stop() {
    discard()
    saveCheckpoint()
    clearRetry()
    release()
    session = null
    setup.resetAccess()
    $('sessionNews').hidden = true
    $('liveArticles').replaceChildren()
    $('autoMic').checked = false
    $('lastReply').hidden = false
    $('coach').classList.remove('on-call')
    input().value = ''
    message()
    for (const id of ['promptLine','challenge','tip','lineReply','topic','summaryText','setupError']) say(id, '')
    label('modelAnswer', '')
    label('lastReply', '')
    scenes(setup.isAI() ? [] : localList())
    view('sessionSetup')
  }

  function pause(hidden = false) {
    setup.stopMemo()
    if (retry && !retry.billing && !retry.settings.progress) expireRetry()
    if (!session || session.done) return playback.cancel()
    if (liveRoom) {
      stop()
      notice(hidden ? 'バックグラウンド通話がオフのため、画面を離れたときに終了しました。' :
        '設定や学習記録を開いたため、通話を終了しました。')
      return
    }
    if (session.paused) return
    if (!session.scene) {
      stop()
      say('setupError', '作問を中断しました。再開するにはもう一度開始してください。')
      return
    }
    session.paused = true
    if (request) message('採点を中断しました。再開後にもう一度回答してください。')
    release()
    $('paused').hidden = false
    $('question').hidden = true
  }

  function resume() {
    if (!session?.paused || document.hidden) return
    session.paused = false
    keepAwake(session)
    $('paused').hidden = true
    $('question').hidden = false
    if (session.waiting) ask()
    else readQuestion()
  }

  // No paid request is sent on a timer. Only repeat the current audio or
  // present the next previously prepared scene when the interval expires.
  function schedule() {
    if (!session || session.paused || session.done) return
    clearInterval(timer)
    const until = Date.now() + session.delay
    const title = session.waiting ? '次の問題まで ' : 'もう一度出題するまで '
    function tick() {
      if (document.hidden) return pause()
      const left = Math.ceil((until - Date.now()) / 1000)
      if (left > 0) {
        say('countdown', title + Math.floor(left / 60) + ':' + String(left % 60).padStart(2, '0'))
      } else if (session.waiting) ask()
      else readQuestion()
    }
    timer = setInterval(tick, 500)
    tick()
  }

  function readQuestion() {
    clearActivity()
    say('countdown', '問題を読み上げています')
    playback.play(session.scene, 'question', played => {
      if (played && session.auto && !input().value && !session.waiting) record()
      else schedule()
    })
  }

  function replay(kind) {
    clearActivity()
    playback.play(session.scene, kind, schedule)
  }

  function ask() {
    session.waiting = false
    session.scene = session.list[session.count]
    const scene = session.scene
    $('working').hidden = $('waitPanel').hidden = true
    $('answerPanel').hidden = $('question').hidden = false
    $('showHint').open = false
    input().value = ''
    message()
    say('topic', scene.topic)
    say('challenge', scene.task)
    say('promptLine', scene.prompt)
    say('tip', scene.hint)
    label('modelAnswer', scene.english)
    progress()
    readQuestion()
  }

  function record() {
    if (cancelMic) {
      clearActivity()
      schedule()
      return
    }
    clearActivity()
    label('meetingMic', 'マイクを準備中…')
    cancelMic = listen({
      onStart() {
        // A manual tap can restore microphone access after a gesture restriction.
        session.auto = $('autoMic').checked
        $('meetingMic').classList.add('active')
        label('meetingMic', '聞いています… タップで中断')
      },
      onResult({ text }) { answer(text) },
      onError(error, fatal) {
        clearActivity()
        if (fatal) session.auto = false
        message(error)
        schedule()
      }
    })
  }

  function complete(feedback) {
    session.done = true
    release()
    setup.resetAccess()
    view('sessionDone')
    say('scoreTitle', session.count + '問正解！')
    say('summaryText', feedback)
    label('lastReply', session.scene.reply)
    if (!session.ai) {
      next = (next + session.count) % meetings.length
      try { localStorage.setItem('eigo.nextScene', meetings[next].id) } catch {}
    }
    playback.play(session.scene, 'reply')
  }

  async function answer(text) {
    if (!session || session.paused || session.done || session.waiting || request) return
    text = text.trim()
    if (!text) return
    clearActivity()
    if (stopRequested(text)) {
      stop()
      toast('定期出題を停止しました')
      return
    }
    const scene = session.scene
    let result
    if (session.ai) {
      const { prompt, task, english } = scene
      input().value = text
      message('AIが回答を確認しています…', 'busy')
      busy(true)
      const controller = request = new AbortController()
      result = await requestCoach({ action: 'grade', scene: { prompt, task, english }, answer: text }, controller, session.provider)
      if (request !== controller) return
      request = null
      busy(false)
      if (typeof result.correct !== 'boolean') {
        message(result.error || '採点できませんでした。もう一度回答してください。')
        session.auto = false
        schedule()
        return
      }
    } else {
      const correct = meetingMatches(text, scene)
      result = { correct, feedback: correct ? '相手に伝わりました。' : 'お手本や登録済みの言い換えと違います。ヒントを見てもう一度。', reply: scene.reply }
    }
    input().value = ''
    const feedback = 'あなたの回答　' + text + '\n' + result.feedback
    if (!result.correct) {
      message(feedback + (session.ai ? '\n' + result.reply : ''))
      if (session.ai) playback.play({ reply: result.reply }, 'reply', schedule)
      else schedule()
      return
    }

    session.count++
    session.waiting = true
    session.scene = { ...scene, reply: result.reply }
    onCorrect()
    progress()
    if (session.count === session.goal) return complete(feedback)
    message('正解！　' + feedback, 'correct')
    $('answerPanel').hidden = true
    $('waitPanel').hidden = false
    say('lineReply', result.reply)
    replay('reply')
  }

  function clearRetry() {
    clearTimeout(retryTimer)
    retry = null
    $('liveRetry').hidden = true
    say('liveRetryNote', '')
  }

  function expireRetry() {
    if (!retry) return
    clearRetry()
    say('liveRetryNote', '再接続用の入力情報を消去しました。設定画面からもう一度開始できます。')
  }

  function showFailure(settings, message, code = 'CONNECTION') {
    const interrupted = Boolean(settings.progress && settings.background)
    const billing = code === 'BILLING'
    const wrongPassword = code === 'PASSWORD'
    const titles = {
      NEWS_EMPTY: 'このテーマのニュースが見つかりません',
      NEWS_UNAVAILABLE: 'ニュースを取得できませんでした',
      PASSWORD: 'パスワードが一致しません',
      BILLING: 'APIの利用枠を確認してください',
      API_KEY: 'OpenAIの認証に失敗しました',
      MIC: 'マイクを利用できません',
      LIMIT: '現在、接続が混み合っています',
      TIMEOUT: '接続がタイムアウトしました'
    }
    say('liveFailureTitle', titles[code] || (interrupted ? '通話が中断されました' : '通話を接続できませんでした'))
    say('liveRetry', interrupted ? '続きから再接続する' : '同じ設定でもう一度接続')
    say('liveFailureMessage', billing ? '練習用パスワードは確認できました。マイクは停止しています。' : message)
    say('liveFailureCode', '確認コード　' + code)
    say('liveBack', wrongPassword ? '練習用パスワードを再入力' : '設定に戻る')
    $('billingHelp').hidden = !billing
    $('liveBack').className = wrongPassword ? 'primary' : 'link'

    // Retain the attempt in this tab only. No browser storage or automatic retries.
    if (!wrongPassword && (!document.hidden || interrupted)) {
      retry = { settings, billing, expires: Date.now() + 300000 }
      retryTimer = setTimeout(expireRetry, 300000)
      $('liveRetry').hidden = false
      const retained = interrupted ? '正解 ' + settings.progress.count + ' / ' + settings.goal + ' 問。進み具合と入力情報' : '再接続用の入力情報'
      say('liveRetryNote', retained + 'をこのタブで最大5分間保持します。「設定に戻る」で消去できます。')
    }
    view('liveFailure')
    $('liveFailureTitle').focus({ preventScroll: true })
  }

  function startLive(settings) {
    discard()
    saveCheckpoint()
    const active = session = { live: true, background: settings.background }
    if (!active.background) keepAwake(active)
    view('liveRoom')
    $('coach').classList.add('on-call')
    setup.resetAccess()
    const room = openLiveRoom(settings, onCorrect, (reason, text, code, progress) => {
      if (active !== session) return
      saveCheckpoint()
      if (reason === 'done') {
        session.done = true
        release()
        $('coach').classList.remove('on-call')
        $('lastReply').hidden = true
        say('scoreTitle', settings.goal + '問正解！')
        say('summaryText', text)
        view('sessionDone')
      } else if (reason === 'error') {
        release()
        session = null
        $('coach').classList.remove('on-call')
        showFailure({ ...settings, progress }, text, code)
      } else {
        stop()
        if (text) notice(text)
        else toast('通話を終了しました')
      }
    })
    // Permission and capability errors may have ended the attempt synchronously.
    if (session === active) liveRoom = room
    else room.close()
  }

  $('liveRetry').onclick = () => {
    if (session || !retry || document.hidden) return
    if (Date.now() >= retry.expires) return expireRetry()
    const { settings } = retry
    clearRetry()
    startLive(settings)
  }
  $('liveBack').onclick = () => {
    stop()
    $('pass').focus()
  }
  $('livePractice').onclick = () => $('meeting').click()

  async function start() {
    const settings = setup.read()
    if (!settings || session) return
    if (settings.live) {
      if (restored?.goal === settings.goal) settings.progress = restored
      return startLive(settings)
    }
    session = { ...settings, count: 0, list: [] }
    keepAwake(session)
    $('paused').hidden = $('question').hidden = true
    $('working').hidden = !settings.ai
    view('sessionLive')
    progress()
    if (settings.ai) {
      // Start synthesis within the actual tap before awaiting the generated lesson.
      playback.play({ reply: "Let's practice." }, 'reply')
      const controller = request = new AbortController()
      const result = await requestCoach({ action: 'generate', count: settings.goal, notes: $('minutes').value.trim() }, controller, session.provider)
      if (request !== controller) return
      request = null
      if (result.scenes?.length !== settings.goal) {
        stop()
        say('setupError', result.error || '作問できませんでした。時間をおいてお試しください。')
        $('setupError').scrollIntoView({ block: 'center' })
        return
      }
      session.list = result.scenes
    } else {
      const list = localList()
      session.list = Array.from({ length: settings.goal }, (_, i) => list[i % list.length])
    }
    ask()
  }

  $('startSession').onclick = start
  $('stopSession').onclick = $('restartSession').onclick = stop
  $('resume').onclick = resume
  $('replay').onclick = readQuestion
  $('replayReply').onclick = $('lastReply').onclick = () => replay('reply')
  $('musicReturn').onclick = () => playback.cancel()
  $('modelAnswer').onclick = () => replay('example')
  $('askNow').onclick = ask
  $('meetingMic').onclick = record
  $('meetingForm').onsubmit = event => {
    event.preventDefault()
    answer(input().value)
  }
  input().oninput = () => {
    clearActivity()
    schedule()
  }
  function foreground() {
    if (document.hidden) return
    if (retry && Date.now() >= retry.expires) expireRetry()
    if (liveRoom) {
      saveCheckpoint()
      liveRoom.recover()
    }
  }
  document.addEventListener('visibilitychange', () => {
    if (!document.hidden) return foreground()
    if (liveRoom && session?.background) {
      // Home / screen lock is not a hang-up. Safari can discard a hidden
      // tab without pagehide, so keep a non-sensitive progress marker.
      saveCheckpoint(liveRoom.snapshot())
      return
    }
    pause(true)
  })
  window.addEventListener('pagehide', event => {
    // Actual navigation must always release the mic. A page cached in browser
    // history may later be restored without running the startup code again.
    if (liveRoom && session?.background) {
      const saved = liveRoom.snapshot()
      liveRoom.suspend()
      if (!event.persisted) expireRetry()
      saveCheckpoint(saved)
      return
    }
    expireRetry()
    pause(true)
  })
  window.addEventListener('pageshow', event => {
    if (!event.persisted) return
    saveCheckpoint()
    foreground()
  })
  return { stop, pause, selectLive: setup.selectLive }
}
