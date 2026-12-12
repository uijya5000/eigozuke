import { createLessonAudio, validPair } from './phrase-audio.js'
import { deviceTimings } from './phrase-speech.js'
import { savedDecks, saveDeck, deleteDeck } from './deck-store.js'

const $ = id => document.getElementById(id)
const names = { topic: 'テーマ', web: 'Web検索', minutes: '議事録' }
const selectionKey = 'eigozuke.selectedDeck'
const temporary = 'このページを閉じると消えます。お題一覧から保存できます。'
const saveError = '端末に保存できませんでした。空き容量とブラウザの設定を確認してください。'

function element(tag, label) {
  const node = document.createElement(tag)
  if (label) node.textContent = label
  return node
}

async function generate(body, password, controller) {
  const timer = setTimeout(() => controller.abort(), 65000)
  try {
    // Static mirrors do not have an API. Check before transmitting any input.
    const endpoint = new URL('./api/phrases', import.meta.url)
    const config = await fetch(endpoint, { cache: 'no-store', redirect: 'error', signal: controller.signal })
    if (!config.ok) throw new Error('お題の作成にはVercel版をご利用ください。')
    if (!(await config.json().catch(() => null))?.configured) throw new Error('お題作成の設定が完了していません。')
    const response = await fetch(endpoint, {
      method: 'POST', mode: 'same-origin', cache: 'no-store', redirect: 'error',
      headers: { Authorization: 'Bearer ' + encodeURIComponent(password), 'Content-Type': 'application/json' },
      signal: controller.signal, body: JSON.stringify(body)
    })
    const result = await response.json().catch(() => null)
    if (!response.ok) {
      throw new Error(result?.error || (response.status === 404 ? 'お題の作成にはVercel版をご利用ください。' : 'お題を作成できませんでした。しばらくしてからお試しください。'))
    }
    if (!result?.title || !Array.isArray(result.phrases) || result.phrases.length !== body.count ||
        !result.phrases.every(p => validPair(p) && p.point &&
          (body.source !== 'web' || /^https:\/\//.test(result.sources?.[p.sourceIndex]?.url)))) {
      throw new Error('お題を読み取れませんでした。テーマを変えてお試しください。')
    }
    const id = crypto.randomUUID?.() ?? crypto.getRandomValues(new Uint32Array(4)).join('-')
    return {
      id, createdAt: Date.now(), source: body.source, title: result.title,
      sources: result.sources || [],
      phrases: result.phrases.map(({ japanese, english, alternatives, point, sourceIndex }, i) =>
        ({ id: id + '-' + i, japanese, english, alternatives, point, sourceIndex }))
    }
  } catch (error) {
    if (controller.signal.aborted) throw new Error('作成に時間がかかっています。問題数を減らしてお試しください。')
    if (error instanceof TypeError) throw new Error('通信状況を確認して、もう一度お試しください。')
    throw error
  } finally {
    clearTimeout(timer)
  }
}

export function initDecks({ onOpen, onSelect, onRemove, onStart, basicCount }) {
  const dialog = $('deckDialog'), library = $('deckLibrary')
  const decks = new Map(), saved = new Set()
  let source, current, request, interacted = false, writing = false

  function remember() {
    try {
      if (saved.has(current)) localStorage.setItem(selectionKey, current)
      else localStorage.removeItem(selectionKey)
    } catch { /* Local storage is optional. */ }
  }
  function select(deck) {
    current = deck?.id
    remember()
    onSelect(deck)
  }
  function setSource(value) {
    source = value
    const minutes = source === 'minutes', web = source === 'web', ai = $('deckAudio').value === 'ai'
    const count = $('deckCount').value
    for (const button of dialog.querySelectorAll('[data-source]')) {
      button.setAttribute('aria-pressed', button.dataset.source === source)
    }
    $('deckPublic').hidden = minutes
    $('deckPrivate').hidden = !minutes
    $('topicLabel').textContent = web ? '検索するテーマ' : '練習したいテーマ'
    $('deckTopicHint').textContent = web
      ? '出典付きで作ります。検索には追加料金がかかります。公開できる言葉だけを入力してください。'
      : 'テーマの基礎知識や、会話で使える表現を選びます。Web検索は行いません。'
    $('deckAudioHelp').textContent = ai
      ? '日本語と英語をまとめて連続再生できます。音声生成は計' + (2 * count) + '回分の追加料金がかかります。'
      : '画面を離れると一時停止します。読み上げ時に端末の提供元に文が送られる場合があります。'
    $('deckTerms').textContent = (minutes ? '議事録をOpenAIに送信します。' : web ?
      'テーマをOpenAIに送信し、Web検索に使います。' : 'テーマをOpenAIに送信します。') +
      (ai ? '作った例文も音声生成のために送ります。' : '') + 'API料金に同意して作成する'
    $('deckConsent').checked = false
    $('deckGenerate').querySelector('span').textContent = count + '問を作る'
    $('deckError').textContent = ''
  }
  function view(id) {
    for (const name of ['deckForm', 'deckProgress', 'deckReady']) $(name).hidden = name !== id
    dialog.scrollTop = 0
  }
  function open() {
    interacted = true
    onOpen()
    $('deckForm').reset()
    setSource('topic')
    view('deckForm')
    dialog.showModal()
  }
  function cancel() {
    request?.abort()
    request = null
    $('deckPass').value = ''
    $('deckConsent').checked = false
  }
  function close() {
    cancel()
    $('deckForm').reset()
    $('deckPreview').replaceChildren()
    $('deckResultTitle').textContent = ''
    dialog.close()
  }
  $('deckClose').onclick = close
  dialog.oncancel = event => { event.preventDefault(); if (!writing) close() }
  window.addEventListener('pagehide', () => { if (dialog.open) close() })
  $('createDeck').onclick = open
  $('deckCancel').onclick = () => {
    cancel()
    view('deckForm')
    $('deckError').textContent = '作成を中止しました。送信済みの処理には料金がかかる場合があります。'
  }
  for (const button of dialog.querySelectorAll('[data-source]')) button.onclick = () => setSource(button.dataset.source)
  for (const button of $('deckExamples').querySelectorAll('button')) button.onclick = () => {
    $('deckTopic').value = button.textContent
    $('deckConsent').checked = false
  }
  for (const id of ['deckTopic', 'deckNotes']) $(id).oninput = () => { $('deckConsent').checked = false }
  for (const id of ['deckAudio', 'deckCount']) $(id).onchange = () => setSource(source)

  function preview(deck, note) {
    $('deckResultCount').textContent = deck.phrases.length + '問ができました'
    $('deckResultTitle').textContent = deck.title
    $('deckPreview').replaceChildren(...deck.phrases.slice(0, 3).map(p => element('li', p.japanese)))
    $('deckResultNote').textContent = note + (saved.has(deck.id) ? 'この端末に保存しました。' : temporary)
    view('deckReady')
  }
  $('deckForm').onsubmit = async event => {
    event.preventDefault()
    if (request) return
    const minutes = source === 'minutes'
    const input = $(minutes ? 'deckNotes' : 'deckTopic').value.trim()
    const password = $('deckPass').value
    const ai = $('deckAudio').value === 'ai', save = $('deckSave').checked
    const count = Number($('deckCount').value)
    const fail = text => {
      $('deckError').textContent = text
      $('deckError').scrollIntoView({ block: 'nearest' })
    }
    if (!input) return fail(minutes ? '議事録を入力してください。' : '練習したいテーマを入力してください。')
    if (!password.trim() || /^sk-/i.test(password.trim())) return fail('練習用パスワードを入力してください。APIキーは使いません。')
    if (!$('deckConsent').checked) return fail('送信内容と料金を確認し、同意にチェックしてください。')
    const body = { source, level: $('deckLevel').value, count, [minutes ? 'notes' : 'topic']: input }
    const controller = request = new AbortController()
    $('deckPass').value = ''
    $('deckMeter').removeAttribute('value')
    $('deckStatus').textContent = source === 'web' ? 'Webで調べてお題を作成中…' : '日英のフレーズを作成中…'
    view('deckProgress')
    try {
      const deck = await generate(body, password, controller)
      if (request !== controller) return
      let note = ''
      if (ai) {
        const onProgress = done => {
          if (request !== controller) return
          $('deckStatus').textContent = 'AI音声を作成中　' + done + ' / ' + count
          $('deckMeter').max = count
          $('deckMeter').value = done
        }
        onProgress(0)
        try {
          Object.assign(deck, await createLessonAudio({ password, phrases: deck.phrases, signal: controller.signal, onProgress }))
        } catch (error) {
          note = error.message + '今回は端末の音声を使います。'
        }
        if (request !== controller) return
      }
      if (!deck.audio) deck.phrases = deviceTimings(deck.phrases)
      decks.set(deck.id, deck)
      if (save) {
        writing = $('deckClose').disabled = $('deckCancel').disabled = true
        try { await saveDeck(deck); saved.add(deck.id) }
        catch { note += saveError }
        finally { writing = $('deckClose').disabled = $('deckCancel').disabled = false }
        if (request !== controller) return
      }
      $('deckForm').reset()
      select(deck)
      preview(deck, note)
    } catch (error) {
      if (request !== controller) return
      view('deckForm')
      $('deckConsent').checked = false
      fail(error.message)
    } finally {
      if (request === controller) request = null
    }
  }
  function start(mode) {
    close()
    onStart(mode)
  }
  $('deckListen').onclick = () => start('listen')
  $('deckPractice').onclick = () => start('speak')

  function renderLibrary() {
    const list = $('deckList')
    list.replaceChildren()
    function row(deck, title, info) {
      const entry = element('div')
      const pick = element('button')
      pick.setAttribute('aria-pressed', current === deck?.id)
      pick.append(element('strong', title), element('small', info))
      pick.onclick = () => { library.close(); if (current !== deck?.id) select(deck) }
      entry.append(pick)
      list.append(entry)
      if (!deck) { pick.id = 'basicDeck'; return }
      const stored = saved.has(deck.id)
      if (!stored) entry.append(action('保存', async () => {
        await saveDeck(deck)
        saved.add(deck.id)
        if (current === deck.id) remember()
      }))
      entry.append(action('削除', async () => {
        if (!confirm('「' + deck.title + '」を削除しますか？')) return
        if (stored) await deleteDeck(deck.id)
        if (current === deck.id) select(null)
        decks.delete(deck.id)
        saved.delete(deck.id)
        onRemove(deck.id)
      }))
    }
    function action(label, fn) {
      const button = element('button', label)
      button.onclick = async () => {
        for (const el of list.querySelectorAll('button')) el.disabled = true
        $('deckStorage').textContent = ''
        try { await fn() }
        catch { $('deckStorage').textContent = label === '保存' ? saveError : '削除できませんでした。もう一度お試しください。' }
        renderLibrary()
      }
      return button
    }
    row(null, '基本のフレーズ', basicCount + '問・収録音声')
    for (const deck of [...decks.values()].sort((a, b) => b.createdAt - a.createdAt)) {
      const info = [deck.phrases.length + '問', names[deck.source], deck.audio ? 'AI音声' : '端末音声',
        saved.has(deck.id) ? '保存済み' : '一時利用', new Date(deck.createdAt).toLocaleDateString('ja-JP')]
      row(deck, deck.title, info.join('・'))
    }
  }
  $('chooseDeck').onclick = () => {
    interacted = true
    onOpen()
    $('deckStorage').textContent = '保存したお題はこのブラウザで使えます。サイトデータを消去するとお題も消えます。'
    renderLibrary()
    library.showModal()
  }
  $('libraryClose').onclick = () => library.close()
  $('libraryCreate').onclick = () => { library.close(); open() }

  const url = new URL(location.href)
  if (url.searchParams.get('make') === '1' && !url.searchParams.has('mode')) {
    url.searchParams.delete('make')
    history.replaceState(null, '', url)
    open()
  }
  function touched() { interacted = true }
  document.addEventListener('click', touched, { once: true, capture: true })
  savedDecks().then(records => {
    for (const deck of records) {
      if (!deck.phrases?.length || !deck.phrases.every(validPair)) continue
      decks.set(deck.id, deck)
      saved.add(deck.id)
    }
    if (library.open) renderLibrary()
    if (!interacted && !url.searchParams.has('mode')) {
      const restored = decks.get(localStorage.getItem(selectionKey))
      if (restored) select(restored)
    }
  }).catch(() => { /* Browsing and temporary lessons work without device storage. */ })
    .finally(() => document.removeEventListener('click', touched, true))
}
