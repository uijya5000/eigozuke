import { createLessonAudio, validPair } from './phrase-audio.js'
import { textService } from './provider-info.js'
import { deviceTimings } from './phrase-speech.js'
import { savedDecks, saveDeck, deleteDeck } from './deck-store.js'

const $ = id => document.getElementById(id)
const endpoint = new URL('./api/phrases', import.meta.url)
const names = { topic: 'テーマ', web: 'Web検索', minutes: '議事録' }
const selectionKey = 'eigozuke.selectedDeck'
const temporary = 'このページを閉じると消えます。お題一覧から保存できます。'
const saveError = '端末に保存できませんでした。空き容量とブラウザの設定を確認してください。'

function element(tag, label) {
  const node = document.createElement(tag)
  if (label) node.textContent = label
  return node
}

async function generate(body, password, controller, provider) {
  const timer = setTimeout(() => controller.abort(), 65000)
  try {
    const response = await fetch(endpoint, {
      method: 'POST', mode: 'same-origin', cache: 'no-store', redirect: 'error',
      headers: {
        Authorization: 'Bearer ' + encodeURIComponent(password),
        'Content-Type': 'application/json', 'X-Text-Provider': provider
      },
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
  // An upgrade may fit in memory but exceed the storage quota. Keep the old
  // saved copy addressable for deletion until the new recording is committed.
  const decks = new Map(), saved = new Map()
  let source, current, request, probe, provider, upgrading
  let interacted = false, writing = false

  function remember() {
    try {
      if (saved.has(current)) localStorage.setItem(selectionKey, current)
      else localStorage.removeItem(selectionKey)
    } catch { /* Local storage is optional. */ }
  }
  function select(deck, options) {
    current = deck?.id
    remember()
    $('upgradeAudio').hidden = !deck || Boolean(deck.audio)
    onSelect(deck, options)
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
    const news = provider?.news && web
    $('deckWeb').textContent = provider?.news ? 'ニュース検索' : 'Web検索'
    $('deckTopic').placeholder = news ? '例　SMBC 決算' : '例　金利が上がるとどうなる？'
    $('deckTopicHint').textContent = news
      ? '直近7日間のニュース見出しから出典付きで作ります。検索できる短いキーワードを入力してください。'
      : web ? '出典付きで作ります。検索には追加料金がかかります。公開できる言葉だけを入力してください。'
      : 'テーマの基礎知識や、会話で使える表現を選びます。Web検索は行いません。'
    $('deckAudioHelp').textContent = ai
      ? 'バックグラウンド再生向けです。OpenAIの音声生成は計' + (2 * count) + '回分の追加料金がかかります。iOSの制御で止まる場合があります。'
      : 'ホーム画面に戻ると停止します。音声生成料はかかりません。読み上げ時に端末の提供元へ文が送られる場合があります。'
    const material = minutes ? '議事録' : news ? 'テーマと記事の見出し' : 'テーマ'
    const search = news ? 'テーマをGoogleニュースやBingで検索し、' : web ? 'Web検索のため' : ''
    $('deckTerms').textContent = provider ? search + material + 'を' + provider.name + 'に送ります。' +
      (ai ? '日英の例文は音声生成のためOpenAIに送ります。' : '') + '送信とAPI料金に同意する' : '送信先を確認後、APIの利用に同意する'
    $('deckConsent').checked = false
    $('deckGenerate').querySelector('span').textContent = count + '問を作る'
    if (provider) $('deckError').textContent = ''
  }
  function view(id) {
    for (const name of ['deckForm', 'deckProgress', 'deckReady']) $(name).hidden = name !== id
    dialog.scrollTop = 0
  }
  // Resolve the destination before consent. Each text request is bound to
  // this provider even if the server settings change while the form is open.
  async function configure() {
    const controller = probe = new AbortController()
    const timer = setTimeout(() => controller.abort(), 10000)
    try {
      const response = await fetch(endpoint, { cache: 'no-store', redirect: 'error', signal: controller.signal })
      if (!response.ok) throw new Error()
      const data = await response.json()
      if (probe !== controller) return
      const available = upgrading ? data.audioConfigured ?? data.configured : data.configured
      if (!available) {
        $('deckProvider').textContent = upgrading ? 'OpenAI音声の設定が必要です。' : 'お題作成の設定が完了していません。'
        return
      }
      if (upgrading) {
        $('deckProvider').textContent = '音声　OpenAI · gpt-4o-mini-tts'
      } else {
        provider = textService(data)
        const audio = $('deckAudio')
        audio.querySelector('[value=ai]').disabled = data.audioConfigured === false
        if (data.audioConfigured === false) audio.value = 'device'
        $('deckProvider').textContent = '作問　' + provider.label
        setSource(source)
      }
      $('deckGenerate').disabled = $('deckConsent').disabled = false
    } catch {
      if (probe === controller) $('deckProvider').textContent = location.hostname.endsWith('.github.io')
        ? '教材を作るには、eigozuke.vercel.app を開いてください。'
        : '接続を確認して、この画面を開き直してください。'
    } finally {
      if (probe === controller) probe = null
      clearTimeout(timer)
    }
  }
  function open(existing) {
    interacted = true
    onOpen()
    upgrading = existing
    provider = null
    $('deckAudio').querySelector('[value=ai]').disabled = false
    $('deckForm').reset()
    $('deckError').textContent = ''
    $('deckProvider').textContent = '接続先を確認しています…'
    $('deckGenerate').disabled = $('deckConsent').disabled = true
    $('deckOptions').hidden = Boolean(existing)
    $('upgradeInfo').hidden = !existing
    $('deckSaveOption').hidden = Boolean(existing && saved.has(existing.id))
    $('deckHeading').querySelector('span').textContent = existing ? '連続再生用の音声を作る' : 'お題を作る'
    if (existing) {
      const count = existing.phrases.length
      $('upgradeTitle').textContent = existing.title + '（' + count + '問）'
      $('upgradeDetail').textContent = '今の例文を1本の音声にまとめます。ホーム画面やロック中も本体スピーカーで再生できます。iOSの制御で止まる場合があります。' +
        (saved.has(existing.id) ? '生成した音声もこの端末に保存します。' : '')
      $('deckTerms').textContent = '日英の例文をOpenAIに送信し、音声生成' + (2 * count) + '回分のAPI料金に同意する。元の資料は送りません。'
      $('deckGenerate').querySelector('span').textContent = 'AI音声を作る'
    } else {
      setSource('topic')
    }
    view('deckForm')
    dialog.showModal()
    configure()
  }
  function cancel() {
    request?.abort()
    request = null
    $('deckPass').value = ''
    $('deckConsent').checked = false
  }
  function close() {
    cancel()
    probe?.abort()
    probe = upgrading = null
    $('upgradeTitle').textContent = ''
    $('deckForm').reset()
    $('deckPreview').replaceChildren()
    $('deckResultTitle').textContent = ''
    dialog.close()
  }
  $('deckClose').onclick = close
  dialog.oncancel = event => { event.preventDefault(); if (!writing) close() }
  window.addEventListener('pagehide', () => { if (dialog.open) close() })
  $('createDeck').onclick = () => open()
  $('upgradeAudio').onclick = () => {
    const deck = decks.get(current)
    if (deck && !deck.audio) open(deck)
  }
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
    $('deckResultCount').textContent = upgrading ? '連続再生用のAI音声ができました' : deck.phrases.length + '問ができました'
    $('deckResultTitle').textContent = deck.title
    $('deckPreview').hidden = Boolean(upgrading)
    $('deckPreview').replaceChildren(...deck.phrases.slice(0, 3).map(p => element('li', p.japanese)))
    const status = saved.get(deck.id) === deck ? 'この端末に保存しました。'
      : saved.has(deck.id) ? '保存済みの例文は残っています。音声はお題一覧から保存し直せます。' : temporary
    $('deckResultNote').textContent = note + status
    view('deckReady')
  }
  $('deckForm').onsubmit = async event => {
    event.preventDefault()
    if (request || $('deckGenerate').disabled || (!upgrading && !provider)) return
    const minutes = source === 'minutes'
    const input = $(minutes ? 'deckNotes' : 'deckTopic').value.trim()
    const password = $('deckPass').value
    const ai = Boolean(upgrading) || $('deckAudio').value === 'ai'
    const save = saved.has(upgrading?.id) || $('deckSave').checked
    const count = upgrading?.phrases.length ?? Number($('deckCount').value)
    const fail = text => {
      $('deckError').textContent = text
      $('deckError').scrollIntoView({ block: 'nearest' })
    }
    if (!upgrading && !input) return fail(minutes ? '議事録を入力してください。' : '練習したいテーマを入力してください。')
    if (!password.trim() || /^sk-/i.test(password.trim())) return fail('練習用パスワードを入力してください。APIキーは使いません。')
    if (!$('deckConsent').checked) return fail('送信内容と料金を確認し、同意にチェックしてください。')
    const body = upgrading ? null : { source, level: $('deckLevel').value, count, [minutes ? 'notes' : 'topic']: input }
    const controller = request = new AbortController()
    $('deckPass').value = ''
    $('deckMeter').removeAttribute('value')
    $('deckStatus').textContent = source === 'web' ? '出典を調べてお題を作成中…' : '日英のフレーズを作成中…'
    view('deckProgress')
    try {
      // Build a fresh object so cancelling or failing an upgrade keeps the
      // currently loaded deck, its playback position and its original ID intact.
      const deck = upgrading ? { ...upgrading } : await generate(body, password, controller, provider.id)
      if (request !== controller) return
      if (!upgrading && provider.news && source === 'web') deck.news = true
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
          if (upgrading) throw error
          note = error.message + '端末の音声を使うため、ホーム画面に戻ると停止します。'
        }
        if (request !== controller) return
      }
      if (!deck.audio) deck.phrases = deviceTimings(deck.phrases)
      decks.set(deck.id, deck)
      if (save) {
        writing = $('deckClose').disabled = $('deckCancel').disabled = true
        try { await saveDeck(deck); saved.set(deck.id, deck) }
        catch { note += saveError }
        finally { writing = $('deckClose').disabled = $('deckCancel').disabled = false }
        if (request !== controller) return
      }
      $('deckForm').reset()
      select(deck, { preserveIndex: Boolean(upgrading) })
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
      if (saved.get(deck.id) !== deck) entry.append(action('保存', async () => {
        await saveDeck(deck)
        saved.set(deck.id, deck)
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
      const info = [deck.phrases.length + '問', deck.news ? 'ニュース検索' : names[deck.source], deck.audio ? 'AI音声' : '端末音声',
        saved.get(deck.id) === deck ? '保存済み' : '一時利用', new Date(deck.createdAt).toLocaleDateString('ja-JP')]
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
      saved.set(deck.id, deck)
    }
    if (library.open) renderLibrary()
    if (!interacted && !url.searchParams.has('mode')) {
      const restored = decks.get(localStorage.getItem(selectionKey))
      if (restored) select(restored)
    }
  }).catch(() => { /* Browsing and temporary lessons work without device storage. */ })
    .finally(() => document.removeEventListener('click', touched, true))
}
