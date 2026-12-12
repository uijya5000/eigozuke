import { openLiveRoom } from './live-room.js'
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
    for (const section of ['sessionSetup', 'sessionLive', 'sessionDone', 'liveRoom']) $(section).hidden = section !== id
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
    release()
    session = null
    setup.resetAccess()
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

  function pause() {
    setup.stopMemo()
    if (!session || session.done) return playback.cancel()
    if (liveRoom) {
      stop()
      say('setupError', '画面を離れたため、通話を終了しました。')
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
      result = await requestCoach({ action: 'grade', scene: { prompt, task, english }, answer: text }, controller)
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

  function startLive(settings) {
    const { goal } = settings
    session = { live: true }
    keepAwake(session)
    view('liveRoom')
    $('coach').classList.add('on-call')
    liveRoom = openLiveRoom(settings, onCorrect, (reason, text) => {
      if (reason === 'done') {
        session.done = true
        release()
        $('coach').classList.remove('on-call')
        $('lastReply').hidden = true
        say('scoreTitle', goal + '問正解！')
        say('summaryText', text)
        view('sessionDone')
      } else {
        stop()
        if (reason === 'error') {
          say('setupError', text)
          $('setupError').scrollIntoView({ block: 'center' })
        } else toast('通話を終了しました')
      }
    })
    setup.resetAccess()
  }

  async function start() {
    const settings = setup.read()
    if (!settings || session) return
    if (settings.live) return startLive(settings)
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
      const result = await requestCoach({ action: 'generate', count: settings.goal, notes: $('minutes').value.trim() }, controller)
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
  document.addEventListener('visibilitychange', () => { if (document.hidden) pause() })
  window.addEventListener('pagehide', pause)
  return { stop, pause, selectLive: setup.selectLive }
}
