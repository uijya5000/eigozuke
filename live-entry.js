// This entry is deliberately outside the offline cache. Earlier workers serve
// the old app at / even with a fresh query string, until the next navigation.
const destination = location.pathname.endsWith('/phrases.html') ? './?make=1'
  : location.pathname.endsWith('/listen.html') ? './' : './?mode=live'
const version = document.querySelector('meta[name="app-version"]').content
const workers = navigator.serviceWorker
let finished = false

function enter() {
  if (finished) return
  finished = true
  location.replace(destination)
}

function failed() {
  if (finished) return
  finished = true
  document.querySelector('[role=status]').textContent = '最新版を確認できませんでした。通信状況を確認してお試しください。'
  document.querySelector('a').hidden = false
}

async function checkVersion() {
  const response = await fetch(destination, { cache: 'no-store' })
  if (response.ok && (await response.text()).includes('name="app-version" content="' + version + '"')) enter()
}

async function openLatest() {
  if (!workers?.controller) return enter()
  setTimeout(failed, 20000)
  workers.addEventListener('controllerchange', () => checkVersion().catch(failed))
  await checkVersion()
  if (finished) return
  const registration = await workers.getRegistration()
  await registration?.update()
  // Activation may already have happened, or may still be downloading lessons.
  if (!finished) await checkVersion()
}

openLatest().catch(failed)
