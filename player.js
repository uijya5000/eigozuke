import { initCoach } from './periodic.js'
import basePhrases from './phrases.js'
import { initDecks } from './decks.js'
import { devicePlayer } from './phrase-speech.js'
import { createListeningMedia } from './listening-media.js'
import { matches, recognize, voiceAvailable } from './voice.js'

const $ = id => document.getElementById(id)
const nativeAudio = $('audio')
const recording = createListeningMedia(nativeAudio)
let audio = nativeAudio, audioURL, activeDeck
let phrases = basePhrases, rows
const pad = n => String(n).padStart(2, '0')
const clock = seconds => Math.floor(seconds / 60) + ':' + pad(Math.floor(seconds % 60))
const day = () => new Date().toDateString()
const speeds = [.75, 1, 1.25, 1.5]
const repeatLabels = ['リピートなし', '全フレーズをリピート', 'このフレーズをリピート']
const newStats = () => ({ day: day(), seconds: 0, attempts: 0, hits: 0, latencySum: 0, measured: 0 })
let prefs = { favorites: [], rate: 1, english: true, repeat: 0, stats: newStats() }
try { Object.assign(prefs, JSON.parse(localStorage.getItem('eigo.web.v1'))) } catch { /* Private browsing. */ }
const save = () => {
  try { localStorage.setItem('eigo.web.v1', JSON.stringify(prefs)) } catch { /* Storage can be disabled. */ }
}
let index = Math.max(0, phrases.findIndex(p => p.id === prefs.id))
let training = false, filtering = false, cancelVoice, toastTimer, clipEnd, clipTimer
let position = phrases[index].start
let pendingPosition = position
let finished = false
const current = () => phrases[index]
const selected = i => prefs.favorites.includes(phrases[i].id)
const press = (el, active) => el.setAttribute('aria-pressed', active)
const setLabel = (el, text) => {
  el.setAttribute('aria-label', text)
  el.title = text
}

function toast(text) {
  clearTimeout(toastTimer)
  $('toast').textContent = text
  $('toast').hidden = false
  toastTimer = setTimeout(() => { $('toast').hidden = true }, 2350)
}

function statistics() {
  if (prefs.stats.day !== day()) prefs.stats = newStats()
  const stats = prefs.stats
  $('daily').textContent = $('total').textContent = clock(stats.seconds)
  $('count').textContent = stats.attempts + ' 回'
  $('meetingHits').textContent = (stats.meetingHits ?? 0) + ' 問'
  $('hits').textContent = stats.hits + ' 回'
  $('average').textContent = stats.measured ? (stats.latencySum / stats.measured).toFixed(1) + ' 秒' : '—'
  return stats
}

function favorite(i) {
  const { id } = phrases[i]
  if (selected(i)) prefs.favorites = prefs.favorites.filter(key => key !== id)
  else prefs.favorites.push(id)
  save()
  updateQueue()
}

function buildRows() {
  $('tracks').replaceChildren()
  rows = phrases.map((p, i) => {
    const row = document.createElement('li')
    row.innerHTML = '<button class="choose"><span class="order"></span><span class="lines"><strong></strong><small lang="en"></small></span></button><button class="favorite icon"><svg class="i"><use href="#heart"/></svg></button>'
    row.querySelector('strong').textContent = p.japanese
    row.querySelector('small').textContent = p.english
    row.querySelector('.choose').onclick = () => {
      select(i, !training)
      if (matchMedia('(max-width:800px)').matches) window.scrollTo(0, 0)
    }
    row.querySelector('.favorite').onclick = () => favorite(i)
    $('tracks').append(row)
    return row
  })
}

function updateQueue() {
  press($('favorites'), filtering)
  press($('save'), selected(index))
  setLabel($('save'), selected(index) ? 'お気に入りから外す' : 'お気に入りに追加')
  $('empty').hidden = !filtering || phrases.some((_, i) => selected(i))
  rows.forEach((row, i) => {
    const active = i === index
    row.hidden = filtering && !selected(i)
    row.classList.toggle('selected', active)
    row.querySelector('.choose').setAttribute('aria-current', active)
    row.querySelector('.order').innerHTML = active
      ? '<svg class="i"><use href="#wave"/></svg>' : pad(i + 1)
    row.querySelector('small').hidden = training || !prefs.english
    const heart = row.querySelector('.favorite')
    setLabel(heart, phrases[i].japanese + (selected(i) ? 'をお気に入りから外す' : 'をお気に入りに追加'))
    press(heart, selected(i))
  })
}

function updatePoint() {
  const p = current()
  const show = p.point && (!training || !$('feedback').hidden)
  $('phrasePoint').hidden = !show
  $('pointText').textContent = show ? p.point : ''
  const source = show && activeDeck?.sources[p.sourceIndex]
  const link = $('pointLink')
  link.hidden = true
  link.removeAttribute('href')
  link.textContent = ''
  if (source && /^https:\/\//.test(source.url)) {
    link.href = source.url
    link.textContent = '出典　' + source.title + ' ↗'
    link.hidden = false
  }
  $('alternatives').hidden = !show || !training || !p.alternatives?.length
  $('alternatives').textContent = $('alternatives').hidden ? '' : p.alternatives.join(' ／ ')
}

function updateTrack() {
  if (!activeDeck) { prefs.id = current().id; save() }
  $('deckTotal').textContent = phrases.length
  updatePoint()
  $('number').textContent = pad(index + 1)
  $('jp').textContent = current().japanese
  updateQueue()
  if (!training && 'mediaSession' in navigator && window.MediaMetadata) {
    try {
      navigator.mediaSession.metadata = new MediaMetadata({
        title: activeDeck?.source === 'minutes' ? '会議のフレーズ' : current().japanese, artist: 'えいご漬け',
        artwork: [{ src: 'icon.png', sizes: '1024x1024', type: 'image/png' }]
      })
    } catch { /* Some browsers limit system media controls. */ }
  }
  if (matchMedia('(min-width:801px)').matches && !rows[index].hidden) {
    const list = $('tracks')
    const item = rows[index].getBoundingClientRect(), box = list.getBoundingClientRect()
    if (item.bottom > box.bottom) list.scrollTop += item.bottom - box.bottom
    if (item.top < box.top) list.scrollTop -= box.top - item.top
  }
  updateProgress()
}

function updateProgress() {
  if (training) return
  const p = current(), length = p.end - p.start
  const elapsed = Math.max(0, Math.min(position - p.start, length))
  const stage = elapsed < p.gap ? 0 : elapsed < p.answer ? 1 : elapsed < p.repeat ? 2 : 3
  $('current').textContent = clock(elapsed)
  $('duration').textContent = clock(length)
  const progress = Math.round(1000 * elapsed / length)
  $('seek').value = progress
  $('seek').style.setProperty('--played', progress / 10 + '%')
  $('seek').setAttribute('aria-valuetext', clock(elapsed) + ' / ' + clock(length))
  document.querySelectorAll('.steps span').forEach((item, n) => item.classList.toggle('active', n === stage))
  const show = stage >= 2 || (stage === 0 && prefs.english)
  $('en').classList.toggle('waiting', !show)
  $('en').textContent = show ? p.english : stage === 1
    ? '英語で言うと？  ' + Math.ceil((p.answer - elapsed) / prefs.rate)
    : '英語を思い出してみよう'
  $('en').lang = show ? 'en' : 'ja'
}

// A continuous recording keeps the phrases playing without a new
// permission-sensitive play() call at each boundary on iOS.
function seek(time) {
  position = time
  if (audio.readyState >= 1) {
    audio.currentTime = time
    pendingPosition = null
  } else pendingPosition = time
  finished = false
  updateProgress()
}
function loaded() {
  if (pendingPosition != null) seek(pendingPosition)
  audio.playbackRate = prefs.rate
}

function configureRecording() {
  recording.configure(audio === nativeAudio && !training && !inMeeting, prefs.repeat === 1)
}

async function play() {
  if (finished) select(0)
  if (audio.error) {
    pendingPosition = position
    audio.load()
  }
  audio.playbackRate = prefs.rate
  try { await (audio === nativeAudio ? recording.play() : audio.play()) }
  catch (error) {
    if (error.name !== 'AbortError') toast('再生できません。通信と音量を確認して、もう一度タップしてください。')
  }
}

function select(i, start = false) {
  if (training) resetPractice()
  index = (i + phrases.length) % phrases.length
  seek(current().start)
  updateTrack()
  if (start) play()
}

function skip(by) { select(index + by, !audio.paused && !training) }

let lastTick
function account() {
  const now = performance.now()
  if (lastTick != null && !training) {
    const stats = statistics()
    const before = Math.floor(stats.seconds)
    stats.seconds += Math.max(0, now - lastTick) / 1000
    if (before !== Math.floor(stats.seconds)) { statistics(); save() }
  }
  lastTick = now
}
function playState() {
  const paused = audio.paused
  $('toggle').querySelector('use').setAttribute('href', paused ? '#play' : '#pause')
  setLabel($('toggle'), paused ? '再生' : '一時停止')
}
function settle() {
  if (lastTick != null) { account(); lastTick = null; save() }
  playState()
}
function timeUpdate() {
  if (inMeeting) return
  if (training) { checkClip(); return }
  if (pendingPosition != null || audio.seeking || finished) return
  if (lastTick != null) account()
  position = audio.currentTime
  if (prefs.repeat === 2 && position >= current().end && !audio.paused) {
    seek(current().start)
    return
  }
  const i = phrases.findLastIndex(p => position + .001 >= p.start)
  if (i !== index && i >= 0) { index = i; updateTrack() }
  updateProgress()
}
function ended() {
  settle()
  if (inMeeting) return
  if (training) { stopClip(); return }
  if (prefs.repeat) select(prefs.repeat === 2 ? index : 0, true)
  else {
    finished = true
    if (!activeDeck) prefs.id = phrases[0].id
    save()
    toast('最後まで聞きました。おつかれさまでした！')
  }
}

function bindAudio(target) {
  const events = {
    onloadedmetadata: loaded, onplay: playState, ontimeupdate: timeUpdate, onended: ended,
    onwaiting: settle, onpause: settle,
    onplaying() { if (!training) lastTick = performance.now(); playState() }
  }
  for (const [name, handler] of Object.entries(events)) {
    target[name] = () => { if (audio === target) handler() }
  }
}

function pauseLesson() {
  stopVoice()
  stopClip()
  settle()
}

function installDeck(deck, { preserveIndex = false } = {}) {
  const keepPosition = preserveIndex && deck && activeDeck?.id === deck.id && index < deck.phrases.length
  pauseLesson()
  recording.reset()
  audio.destroy?.()
  if (audioURL) URL.revokeObjectURL(audioURL)
  audioURL = null
  activeDeck = deck
  phrases = deck?.phrases ?? basePhrases
  filtering = false
  $('deckName').textContent = deck?.title ?? '基本のフレーズ'
  $('audioKind').hidden = !deck
  $('audioKind').textContent = !deck ? '' : deck.audio ? 'OpenAIで生成した音声です。'
    : '端末の読み上げはホーム画面に戻ると停止します。'
  if (deck && !deck.audio) {
    audio = devicePlayer(phrases, message => {
      if (training) stopClip()
      toast(message)
    })
    nativeAudio.removeAttribute('src')
  } else {
    audio = nativeAudio
    if (deck) audioURL = URL.createObjectURL(deck.audio)
    nativeAudio.src = audioURL ?? 'lesson.m4a'
  }
  configureRecording()
  nativeAudio.load()
  bindAudio(audio)
  audio.playbackRate = prefs.rate
  buildRows()
  const first = deck ? 0 : Math.max(0, phrases.findIndex(p => p.id === prefs.id))
  select(keepPosition ? index : first)
  playState()
}

$('toggle').onclick = () => audio.paused ? play() : audio.pause()
$('next').onclick = () => skip(1)
$('prev').onclick = () => skip(-1)
$('seek').oninput = event => {
  const p = current()
  seek(p.start + (p.end - p.start - .01) * Number(event.target.value) / 1000)
}
$('favorites').onclick = () => { filtering = !filtering; updateQueue() }
$('save').onclick = () => favorite(index)

function settings() {
  configureRecording()
  $('speed').textContent = (prefs.rate % 1 ? prefs.rate : prefs.rate.toFixed(1)) + '×'
  $('rate').value = prefs.rate
  $('showEnglish').checked = prefs.english
  audio.playbackRate = prefs.rate
  setLabel($('speed'), '再生速度 ' + prefs.rate + '倍')
  setLabel($('repeat'), repeatLabels[prefs.repeat])
  press($('repeat'), prefs.repeat > 0)
  $('repeat').classList.toggle('one', prefs.repeat === 2)
  document.querySelector('.steps span:nth-of-type(2)').textContent = +(3 / prefs.rate).toFixed(1) + '秒考える'
  updateProgress()
  save()
}
for (const speed of speeds) $('rate').add(new Option(speed + '倍', speed))
$('rate').onchange = () => { prefs.rate = Number($('rate').value); settings() }
$('speed').onclick = () => {
  prefs.rate = speeds[(speeds.indexOf(prefs.rate) + 1) % speeds.length]
  settings()
  toast('再生速度 ' + prefs.rate + '倍')
}
$('repeat').onclick = () => {
  prefs.repeat = (prefs.repeat + 1) % 3
  settings()
  toast(repeatLabels[prefs.repeat])
}
$('showEnglish').onchange = () => { prefs.english = $('showEnglish').checked; settings(); updateQueue() }

function showDialog(record) {
  coach.pause()
  stopVoice()
  statistics()
  $('heading').textContent = record ? '今日の学習記録' : '設定'
  $('report').hidden = !record
  $('preferences').hidden = record
  $('dialog').showModal()
}
$('settings').onclick = () => showDialog(false)
$('stats').onclick = () => showDialog(true)
$('close').onclick = () => $('dialog').close()
$('dialog').onclick = e => { if (e.target === $('dialog') && e.target.matches(':not(:hover)')) $('dialog').close() }

// Training never starts the microphone automatically, including on track changes.
function stopVoice() {
  cancelVoice?.()
  cancelVoice = null
  $('mic').classList.remove('active')
  $('mic').querySelector('span').textContent = '英語で答える'
}
function stopClip() {
  audio.pause()
  clearInterval(clipTimer)
  clipEnd = null
}
function checkClip() {
  if (clipEnd != null && pendingPosition == null && !audio.seeking && audio.currentTime >= clipEnd) stopClip()
}
function clip(example) {
  stopVoice()
  stopClip()
  const p = current()
  seek(p.start + (example ? p.answer : 0))
  clipEnd = p.start + (example ? p.repeat - .4 : p.gap + .15)
  clipTimer = setInterval(checkClip, 50)
  play()
}
function resetPractice() {
  stopClip()
  stopVoice()
  $('feedback').hidden = true
  $('phrasePoint').hidden = true
  $('practice').hidden = false
  $('answer').value = ''
  $('message').textContent = ''
  $('en').textContent = ''
  $('en').classList.remove('waiting')
}
let inMeeting = false, activeMode = 'listen'
const coach = initCoach({
  toast, onCorrect() {
    const stats = statistics()
    stats.meetingHits = (stats.meetingHits ?? 0) + 1
    statistics()
    save()
  }
})
function changeMode(mode) {
  const speak = mode === 'speak'
  const live = mode === 'live'
  const meeting = mode === 'meeting' || live
  if (mode === activeMode) return
  activeMode = mode
  if (inMeeting) coach.stop()
  inMeeting = meeting
  $('deckTools').hidden = $('standardPlayer').hidden = $('standardQueue').hidden = meeting
  $('coach').hidden = $('scenePanel').hidden = !meeting
  press($('meeting'), mode === 'meeting')
  press($('liveSource'), live)
  if (meeting) coach.selectLive(live)
  const url = new URL(location.href)
  if (meeting) url.searchParams.set('mode', mode)
  else url.searchParams.delete('mode')
  history.replaceState(null, '', url)
  settle()
  resetPractice()
  training = speak
  configureRecording()
  document.body.classList.toggle('training', speak)
  $('training').hidden = !speak
  $('listening').hidden = speak
  press($('listen'), !speak && !meeting)
  press($('speak'), speak)
  if (meeting) {
    try { if ('mediaSession' in navigator) navigator.mediaSession.metadata = null } catch {}
  } else select(index)
}
function review(text, latency) {
  stopVoice()
  stopClip()
  const valid = text && matches(text, current())
  let verdict = 'お手本'
  if (text) {
    const stats = statistics()
    stats.attempts++
    if (valid) stats.hits++
    verdict = valid ? '例文と一致しました' : 'お手本と比べてみよう'
    if (latency != null) {
      stats.latencySum += latency
      stats.measured++
      verdict += '　反応 ' + latency.toFixed(1) + '秒'
    }
    save()
  }
  $('practice').hidden = true
  $('feedback').hidden = false
  updatePoint()
  $('verdict').textContent = verdict
  $('response').textContent = text ? 'あなたの回答　' + text : ''
  $('en').lang = 'en'
  $('en').textContent = current().english
  $('advance').textContent = index === phrases.length - 1 ? '最初の問題へ' : '次の問題'
}
$('listen').onclick = () => changeMode('listen')
$('speak').onclick = () => changeMode('speak')
$('meeting').onclick = () => changeMode('meeting')
$('liveSource').onclick = () => changeMode('live')
$('promptAudio').onclick = () => clip(false)
$('example').onclick = () => clip(true)
$('retry').onclick = resetPractice
$('reveal').onclick = () => review('')
$('advance').onclick = () => select(index + 1)
$('typed').onsubmit = event => {
  event.preventDefault()
  if (!$('answer').value.trim()) { $('answer').focus(); return }
  review($('answer').value.trim())
}
$('mic').hidden = !voiceAvailable()
if ($('mic').hidden) $('privacy').textContent = 'この環境では文字で回答できます。'
$('mic').onclick = () => {
  if (cancelVoice) { stopVoice(); return }
  stopClip()
  $('message').textContent = ''
  $('mic').classList.add('active')
  $('mic').querySelector('span').textContent = '準備中… タップで中止'
  cancelVoice = recognize({
    onStart() { $('mic').querySelector('span').textContent = '録音中… タップで中止' },
    onEnd({ text, latency, error }) {
      stopVoice()
      if (error) $('message').textContent = error
      else review(text, latency)
    }
  })
}

if ('mediaSession' in navigator) {
  const actions = { play: () => { if (!training && !inMeeting) play() }, pause: () => audio.pause(),
    previoustrack: () => skip(-1), nexttrack: () => skip(1) }
  for (const [name, handler] of Object.entries(actions)) {
    try { navigator.mediaSession.setActionHandler(name, () => { if (!inMeeting) handler() }) } catch { /* Optional on iOS. */ }
  }
}
document.addEventListener('visibilitychange', () => {
  if (document.hidden) {
    if (training) { stopClip(); stopVoice() }
    if (lastTick != null) account()
    save()
  } else statistics()
})
window.addEventListener('pagehide', () => { stopVoice(); save() })
$('offline').textContent = 'オフライン再生の準備中です。'
if ('serviceWorker' in navigator && location.protocol !== 'file:') {
  navigator.serviceWorker.register('./sw.js').then(() => navigator.serviceWorker.ready)
    .then(() => { $('offline').textContent = 'オフライン再生の準備ができています。' })
    .catch(() => { $('offline').textContent = 'オフライン再生を準備できませんでした。' })
} else $('offline').textContent = 'この環境はオフライン保存に対応していません。'
bindAudio(audio)
buildRows()
statistics()
settings()
updateTrack()
if (audio.readyState >= 1) seek(position)

const initialMode = new URL(location.href).searchParams.get('mode')
if (initialMode === 'meeting' || initialMode === 'live') changeMode(initialMode)

initDecks({
  basicCount: basePhrases.length,
  onOpen: pauseLesson,
  onSelect: installDeck,
  onRemove(id) {
    prefs.favorites = prefs.favorites.filter(key => !key.startsWith(id + '-'))
    save()
  },
  onStart(mode) {
    changeMode(mode)
    window.scrollTo(0, 0)
    if (mode === 'listen') play()
  }
})
