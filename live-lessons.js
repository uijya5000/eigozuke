const $ = id => document.getElementById(id)
const endpoint = new URL('./api/news', import.meta.url)
const topicsKey = 'eigo.news.topics'
const choiceKey = 'eigo.lesson.choice'
const names = { daily: '日常英会話', meeting: '議事録から練習', topic: 'テーマ指定', news: '最新ニュース' }
const samples = {
  daily: ['週末にしたいことを伝えましょう。', 'Any plans for the weekend?', 'I might go hiking if it’s sunny.', 'Sounds fun! Where do you usually hike?'],
  meeting: ['金曜までに資料を送ると伝えましょう。', 'When can you send me the slides?', 'I can send them by Friday.', 'Great, thanks. Could you include the latest numbers?'],
  topic: ['金融をテーマにした会話の例です。', 'What makes you trust a bank?', 'I want clear fees and reliable support.', 'How would you compare two banks?'],
  news: ['AIが英語で見出しを紹介します。自分の意見と理由を英語で答えましょう。', 'How could higher rates affect borrowers?', 'Their monthly payments could go up.', 'What might they do to manage that change?']
}

export function lessonName(lesson) {
  const subject = lesson.topics?.join('・') || lesson.topic
  return names[lesson.mode] + (subject ? '　' + subject : '')
}

const dateLabel = new Intl.DateTimeFormat('ja-JP', { timeZone: 'Asia/Tokyo', month: 'numeric', day: 'numeric' })
const timeLabel = new Intl.DateTimeFormat('ja-JP', { timeZone: 'Asia/Tokyo', month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
export function renderNews(container, data) {
  container.replaceChildren()
  const title = document.createElement('p')
  title.textContent = timeLabel.format(new Date(data.fetchedAt)) + ' 取得（日本時間）'
  container.append(title)
  for (const item of data.articles) {
    let url
    try { url = new URL(item.url) } catch { continue }
    if (url.protocol !== 'https:' || url.username || url.password) continue
    const link = document.createElement('a')
    link.href = url.href
    link.target = '_blank'
    link.rel = 'noopener noreferrer'
    const source = document.createElement('span')
    source.textContent = [item.topic, item.source, dateLabel.format(new Date(item.publishedAt)) + ' 掲載 ↗'].join(' · ')
    link.append(source, item.title)
    container.append(link)
  }
  if (data.missing?.length) {
    const warning = document.createElement('p')
    warning.textContent = data.missing.join('・') + ' の見出しは取得できませんでした。'
    container.append(warning)
  }
  container.hidden = false
}

function readTopics() {
  const topics = $('newsTopics').value.normalize('NFKC').split(/[,、]/).map(s => s.trim()).filter(Boolean)
  if (!topics.length || topics.length > 3 || topics.some(topic =>
    !/[\p{L}\p{N}]/u.test(topic) || !/^[\p{L}\p{N}\p{M} .+&'’()・%\-]{1,40}$/u.test(topic) || /\bsk-|www\./i.test(topic))) return
  return topics
}

const errors = {
  TOPICS: '検索するキーワードを1件40文字以内で、3件まで入力してください。',
  PASSWORD: '練習用パスワードを確認してください。',
  NEWS_EMPTY: '直近7日間に該当する見出しがありません。短いキーワードに変えてください。',
  NEWS_UNAVAILABLE: 'ニュースを取得できません。時間をおいて再度お試しください。'
}

export function createLessons(onModeChange) {
  let mode = 'news', pending
  const buttons = document.querySelectorAll('.lesson-modes button')
  const actions = document.querySelectorAll('#newsActions button')
  const report = text => { $('newsResult').textContent = text }
  function scheduleLabel(active) {
    document.querySelector('.news-time').textContent = active ? '毎朝6時台・日本時間' : '毎朝の検索は停止中'
  }

  try {
    const saved = JSON.parse(localStorage.getItem(topicsKey))
    if (Array.isArray(saved)) {
      if (saved.length) $('newsTopics').value = saved.join('、')
      scheduleLabel(saved.length > 0)
    }
    const prefs = JSON.parse(localStorage.getItem(choiceKey))
    if (Object.hasOwn(names, prefs?.mode)) mode = prefs.mode
    if (['easy','standard','advanced'].includes(prefs?.level)) $('liveLevel').value = prefs.level
  } catch { /* A private tab can use all modes without storage. */ }

  function busy(value) {
    for (const button of actions) button.disabled = value
  }
  function reset() {
    pending?.abort()
    pending = null
    busy(false)
    report('')
    $('newsList').hidden = true
    $('newsList').replaceChildren()
    $('scheduleSettings').open = false
  }

  function show(live) {
    for (const button of buttons) button.setAttribute('aria-pressed', button.dataset.mode === mode)
    for (const kind of ['daily', 'news', 'topic']) $(kind + 'Fields').hidden = mode !== kind
    $('newsActions').hidden = !live || mode !== 'news'
    $('liveNotes').hidden = !live || mode !== 'meeting'
    $('liveNotes').open = !$('liveNotes').hidden
    $('roleSettings').hidden = !live
    $('memoOptional').hidden = live
    $('minutes').placeholder = live ? '共有してよい議事録を入力してください。人名や機密情報は除いてください。' :
      '会議メモを入力してください。空欄なら一般的な会議を題材にします。'
    const [cue, ...lines] = samples[mode]
    $('exampleCue').textContent = cue
    document.querySelectorAll('#liveGuide div p').forEach((p, i) => { p.textContent = lines[i] })
    $('levelLabel').textContent = $('liveLevel').selectedOptions[0].textContent
    if (live) $('firstNote').textContent = mode === 'news' ? '開始するとAIがニュースを英語で紹介し、質問します。' :
      'AIの問いかけに英語で答えてください。'
  }

  for (const button of buttons) button.onclick = () => {
    if (mode === button.dataset.mode) return
    mode = button.dataset.mode
    reset()
    $('useLiveNotes').checked = $('allowAI').checked = $('memoConsent').checked = false
    $('setupError').textContent = ''
    // An implicit role from a previous scenario should not follow the user.
    $('learnerRole').value = $('aiRole').value = ''
    show(true)
    onModeChange()
  }
  $('liveLevel').onchange = () => { $('levelLabel').textContent = $('liveLevel').selectedOptions[0].textContent }
  for (const button of document.querySelectorAll('#topicExamples button')) {
    button.onclick = () => {
      $('liveTopic').value = button.textContent
      $('allowAI').checked = false
    }
  }
  for (const id of ['newsTopics', 'liveTopic', 'learnerRole', 'aiRole', 'dailyScene']) {
    $(id).addEventListener('input', () => {
      $('allowAI').checked = false
      if (id === 'newsTopics') reset()
    })
  }

  async function manage(action) {
    if (mode !== 'news' || pending) return
    const password = $('pass').value
    if (!password || /^sk-/.test(password)) {
      report('練習用パスワードを入力してください。APIキーは使用しません。')
      $('pass').focus()
      return
    }
    const body = { action }
    if (action === 'save' || action === 'preview') {
      body.topics = readTopics()
      if (!body.topics) return report(errors.TOPICS)
    }
    const controller = pending = new AbortController()
    const timeout = setTimeout(() => controller.abort(), 16000)
    busy(true)
    report(action === 'preview' ? '新しい見出しを探しています…' : '設定を確認しています…')
    $('newsList').hidden = true
    try {
      const response = await fetch(endpoint, {
        method: 'POST', cache: 'no-store', mode: 'same-origin', redirect: 'error', signal: controller.signal,
        headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + encodeURIComponent(password) },
        body: JSON.stringify(body)
      })
      const data = await response.json()
      if (pending !== controller) return
      if (!response.ok) return report(errors[data.code] || '設定を確認できません。通信状況を確認してください。')
      if (action === 'preview') {
        renderNews($('newsList'), data)
        report('直近7日間から選びました。見出しをタップすると出典が開きます。')
        return
      }
      if (!Array.isArray(data.topics)) throw new Error()
      const enabled = data.topics.length > 0
      if (enabled) $('newsTopics').value = data.topics.join('、')
      if (action === 'load') $('allowAI').checked = false
      scheduleLabel(enabled)
      try {
        localStorage.setItem(topicsKey, JSON.stringify(data.topics))
        if (enabled) localStorage.setItem(choiceKey, JSON.stringify({ mode, level: $('liveLevel').value }))
      } catch {}
      report(enabled ? (action === 'save' ? '毎朝のテーマを保存しました。' : '登録済みのテーマを読み込みました。') + data.topics.join('・') :
        '毎朝の自動検索は停止中です。通話時の検索は利用できます。')
    } catch {
      if (pending === controller) report('通信できません。少し待ってからもう一度お試しください。')
    } finally {
      clearTimeout(timeout)
      if (pending === controller) { pending = null; busy(false) }
    }
  }
  for (const action of ['preview','save','load','stop']) $(action + 'News').onclick = () => manage(action)

  function read() {
    const invalid = text => { $('setupError').textContent = text }
    if (pending) return invalid('見出しや設定の確認が終わるまでお待ちください。')
    const lesson = { mode, level: $('liveLevel').value }
    for (const key of ['aiRole', 'learnerRole']) if ($(key).value.trim()) lesson[key] = $(key).value.trim()
    if (mode === 'daily' && $('dailyScene').value) lesson.topic = $('dailyScene').value
    if (mode === 'topic') {
      lesson.topic = $('liveTopic').value.trim()
      if (!lesson.topic) return invalid('話したいテーマを入力してください。')
    }
    if (mode === 'news') {
      lesson.topics = readTopics()
      if (!lesson.topics) return invalid(errors.TOPICS)
    }
    if (mode === 'meeting' && (!$('liveNotes').open || !$('minutes').value.trim() || !$('useLiveNotes').checked)) {
      return invalid('議事録を入力して「表示した会議メモをこの会話に使う」にチェックしてください。')
    }
    try { localStorage.setItem(choiceKey, JSON.stringify({ mode, level: lesson.level })) } catch {}
    return lesson
  }
  return { show, reset, read, mode: () => mode }
}
