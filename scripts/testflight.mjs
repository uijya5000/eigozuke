// Only used on the protected runner. No Apple credentials or responses in logs.
import { createPrivateKey, sign } from 'node:crypto'
import { execFileSync } from 'node:child_process'
import { appendFileSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

const bundle = 'com.uijya5000.eigozuke'
class ReleaseError extends Error {}

export function signingInfo(input) {
  const text = input?.trim()
  if (!text) throw new ReleaseError('Missing ASC_SIGNING_B64 in the testflight-eigozuke-1 environment. No Apple request was made.')
  // A multiline environment secret can be entered directly on iPhone.
  // Retain compatibility with the original single-line Base64 value.
  const record = text.includes('-----BEGIN PRIVATE KEY-----') ? text : Buffer.from(text,'base64').toString('utf8')
  const [team, issuer, kid, ...lines] = record.trim().split(/\r?\n/).map(line=>line.trim())
  const pem = lines.join('\n')
  if (!/^[A-Z0-9]{10}$/.test(team) || !/^[A-Z0-9]{10}$/.test(kid) ||
      !/^[a-f\d]{8}-(?:[a-f\d]{4}-){3}[a-f\d]{12}$/i.test(issuer) ||
      !/^-----BEGIN PRIVATE KEY-----\n[A-Za-z\d+/=\n]+\n-----END PRIVATE KEY-----$/.test(pem)) {
    throw new ReleaseError('Invalid ASC_SIGNING_B64. Expected Team ID, Issuer ID, Key ID and the full .p8 contents on separate lines.')
  }
  try {
    const key = createPrivateKey(pem)
    if (key.asymmetricKeyType !== 'ec' || key.asymmetricKeyDetails?.namedCurve !== 'prime256v1') throw new Error()
  } catch {
    throw new ReleaseError('Invalid App Store Connect .p8 key. No Apple request was made.')
  }
  return {team, issuer, kid, pem}
}

function appleToken({issuer, kid, pem}) {
  const now = Math.floor(Date.now() / 1000)
  const encode = data => Buffer.from(JSON.stringify(data)).toString('base64url')
  const head = encode({alg: 'ES256', kid, typ: 'JWT'})
  const claims = encode({iss: issuer, iat: now-10, exp: now+240, aud: 'appstoreconnect-v1'})
  const message = head + '.' + claims
  const signature = sign('sha256', Buffer.from(message),
    {key: createPrivateKey(pem), dsaEncoding: 'ieee-p1363'})
  return message + '.' + signature.toString('base64url')
}

async function lookup(route, params, config, request) {
  const url = new URL('https://api.appstoreconnect.apple.com/v1/' + route)
  url.search = new URLSearchParams(params)
  const reply = await request(url, {
    method: 'GET', redirect: 'error', signal: AbortSignal.timeout(30000),
    headers: {Authorization: 'Bearer ' + appleToken(config)}
  })
  if (!reply.ok) throw new ReleaseError('Apple lookup failed for ' + route + ' (HTTP ' + reply.status + ').')
  const {data} = await reply.json()
  if (!Array.isArray(data)) throw new ReleaseError('Apple did not return a list. Stopping.')
  return data
}

export async function preflight(config, number, request = fetch) {
  if (typeof number !== 'string' || !/^[1-9]\d{0,8}$/.test(number)) {
    throw new ReleaseError('Missing or invalid TestFlight build number.')
  }
  const apps = await lookup('apps', {'filter[bundleId]': bundle, 'fields[apps]': 'bundleId'}, config, request)
  const app = apps[0]
  if (apps.length !== 1 || app?.attributes?.bundleId !== bundle || !/^\d+$/.test(app.id)) {
    throw new ReleaseError('Expected one existing Eigozuke app in this team. Check the Apple app record.')
  }
  const builds = await lookup('builds', {'filter[app]': app.id, 'filter[version]': number, limit: '1'}, config, request)
  if (builds.length) throw new ReleaseError('Build ' + number + ' already exists. Review TestFlight before uploading again.')
  return app.id
}

export function options(teamID) {
  return {teamID, method: 'app-store-connect', destination: 'upload', signingStyle: 'automatic',
          testFlightInternalTestingOnly: true, manageAppVersionAndBuildNumber: false, uploadSymbols: true}
}

function report(line) {
  console.log(line)
  appendFileSync(process.env.GITHUB_STEP_SUMMARY, line + '\n\n')
}

function exportArchive(config) {
  const root = process.env.RUNNER_TEMP
  const dir = mkdtempSync(join(root,'eigozuke-'))
  try {
    const key = join(dir,'AuthKey_' + config.kid + '.p8')
    const settings = join(dir, 'ExportOptions.plist')
    writeFileSync(key, config.pem + '\n', {mode: 0o600})
    writeFileSync(settings, JSON.stringify(options(config.team)), {mode: 0o600})
    execFileSync('/usr/bin/plutil', ['-convert', 'xml1', settings], {stdio: 'pipe'})
    try {
      execFileSync('/usr/bin/xcodebuild', [
        '-exportArchive', '-archivePath', join(root,'Eigozuke.xcarchive'),
        '-exportOptionsPlist', settings, '-exportPath', join(dir,'Export'),
        '-allowProvisioningUpdates', '-authenticationKeyPath', key,
        '-authenticationKeyID', config.kid, '-authenticationKeyIssuerID', config.issuer
      ], {stdio: 'pipe', maxBuffer: 16*1024*1024})
    } catch (error) {
      const raw = String(error.stdout) + String(error.stderr)
      const hints = [
        [/app group|application-groups/i,'App Group'],
        [/eigozuke\.widgets|\.appex/i,'widget extension'],
        [/cloud.managed|signing certificate/i,'cloud signing'],
        [/provisioning profile|entitlements/i,'provisioning or entitlements'],
        [/has already been used|redundant binary/i,'duplicate build'],
        [/invalid.*bundle/i,'bundle'],
        [/agreement|contract/i,'Apple agreements'],
        [/authentication|not authorized|unauthorized/i,'account permissions']
      ].filter(([pattern])=>pattern.test(raw)).map(([,hint])=>hint)
      const codes = [...new Set(raw.match(/\bITMS-\d{4,6}\b/g) ?? [])].slice(0,6)
      throw new ReleaseError('Xcode signing or upload failed. ' + [...hints,...codes].join(', '))
    }
  } finally { rmSync(dir, {recursive:true, force:true}) }
}

async function main() {
  if (process.platform !== 'darwin' || !process.env.RUNNER_TEMP || process.env.GITHUB_EVENT_NAME !== 'push' ||
      process.env.GITHUB_REPOSITORY !== 'uijya5000/eigozuke' || process.env.GITHUB_REF !== 'refs/heads/testflight-1-0-1') {
    throw new ReleaseError('This command only runs in the Eigozuke internal release job.')
  }
  const input = process.env.ASC_SIGNING_B64
  delete process.env.ASC_SIGNING_B64
  const config = signingInfo(input)
  const number = process.env.BUILD_NUMBER
  const version = process.env.APP_VERSION
  if (!/^\d+\.\d+(?:\.\d+)?$/.test(version)) throw new ReleaseError('Invalid marketing version.')
  const app = await preflight(config, number)
  report('Verified existing com.uijya5000.eigozuke and unused build ' + number + ' with Apple.')
  exportArchive(config)
  report('Xcode completed the internal TestFlight upload for Eigozuke ' + version + ' (' + number + ').')
  // Report processing separately, so a delay never invites a duplicate upload.
  for (let n=0; n<12; n++) {
    await new Promise(done=>setTimeout(done,15000))
    let items
    try {
      items = await lookup('builds', {'filter[app]': app, 'filter[version]': number, limit:'1'}, config, fetch)
    } catch { break }
    const state = items[0]?.attributes?.processingState
    if (state === 'VALID') {
      report('Apple processing is complete. Verify compliance and internal tester assignment in TestFlight.')
      return
    }
    if (state === 'INVALID' || state === 'FAILED') {
      throw new ReleaseError('Apple did not accept the uploaded build. Review App Store Connect.')
    }
  }
  report('Processing not confirmed yet. Check App Store Connect before any further upload.')
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  main().catch(error => {
    console.error('::error::' + (error instanceof ReleaseError ? error.message : 'Unable to complete release. Check Apple access.'))
    process.exitCode = 1
  })
}
