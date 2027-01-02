// This job can only read GitHub. It never handles Apple credentials.
import {execFileSync} from 'node:child_process'
import {appendFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {pathToFileURL} from 'node:url'
import {setTimeout as sleep} from 'node:timers/promises'

const repo = 'uijya5000/eigozuke'
const owner = 'uijya5000'
const project = 'Eigozuke.xcodeproj/project.pbxproj'
const controller = ['.github/workflows/testflight.yml', 'scripts/release-gate.mjs',
                    'scripts/testflight.mjs', 'scripts/testflight.test.mjs']
const git = (...args) => execFileSync('git', args, {encoding:'utf8'}).trim()
const api = route => JSON.parse(execFileSync('gh', ['api','repos/' + repo + '/' + route], {encoding:'utf8'}))

function requireCheck(ok, message) {
  if (!ok) throw new Error(message)
}

export function releaseVersion(pbx) {
  function setting(key, format) {
    const values = [...pbx.matchAll(new RegExp('^\\s*' + key + '\\s*=\\s*([^;]+);','gm'))].map(match=>match[1].trim())
    // Debug and Release for the app, widget and hosted tests.
    requireCheck(values.length === 6 && new Set(values).size === 1 && format.test(values[0]), 'Inconsistent or missing ' + key)
    return values[0]
  }
  return {build:setting('CURRENT_PROJECT_VERSION',/^[1-9]\d{0,8}$/),
          version:setting('MARKETING_VERSION',/^\d+\.\d+(?:\.\d+)?$/)}
}

export function shouldUpload(previous, current, controllerChanged) {
  requireCheck(Number(current.build) >= Number(previous.build), 'Refusing a previous build number')
  if (previous.build === current.build) return false
  requireCheck(!controllerChanged, 'Release automation must be updated separately from a build bump')
  return true
}

export function checkRun(run, revision) {
  requireCheck(run?.head_sha === revision && run.head_branch === 'ios' &&
    run.event === 'push' && run.path === '.github/workflows/ios.yml' &&
    run.head_repository?.full_name === repo && run.actor?.login === owner &&
    run.triggering_actor?.login === owner && Number.isSafeInteger(run.id),
    'Native CI does not match the owner and tested iOS revision')
  if (run.status !== 'completed') return false
  requireCheck(run.conclusion === 'success', 'Native CI did not pass')
  return true
}

export function checkSteps(jobs) {
  const required = ['Build the iPhone app without signing',
                    'Launch the SwiftUI app and capture the listening screen', 'Run the hosted tests']
  requireCheck(jobs.some(job=>job.name === 'verify' && job.conclusion === 'success' &&
    required.every(name=>job.steps?.some(step=>step.name === name && step.conclusion === 'success'))),
    'Missing successful iPhone build, launch or tests')
}

// A setup fix may require new workflow code. A GitHub rerun would use the
// old workflow. Allow an explicit empty commit retry of a failed upload only.
export function checkRetry(run, jobs, id) {
  requireCheck(run?.id === id && run.status === 'completed' && run.conclusion === 'failure' &&
    run.event === 'push' && run.head_branch === 'testflight-1-0-1' &&
    run.path === '.github/workflows/testflight.yml' && run.head_repository?.full_name === repo &&
    run.actor?.login === owner && run.triggering_actor?.login === owner &&
    /^[0-9a-f]{40}$/.test(run.head_sha), 'Not a failed owner release')
  requireCheck(jobs.some(job=>job.name === 'verify' && job.conclusion === 'success') &&
    jobs.some(job=>job.name === 'distribute' && job.conclusion === 'failure' &&
      job.steps?.some(step=>step.name === 'Check existing Apple registration and upload for internal TestFlight' &&
        step.conclusion === 'failure')), 'Only failed signing or upload jobs are eligible for retry')
}

function retryFailedRelease(before) {
  const match = /^Retry internal TestFlight run ([1-9]\d{0,14})$/.exec(git('show','-s','--format=%B','HEAD'))
  if (!match) return false
  requireCheck(git('show','-s','--format=%P','HEAD') === before &&
    git('rev-parse','HEAD^{tree}') === git('rev-parse',before + '^{tree}'), 'Retry must be a single empty commit')
  const route = 'actions/runs/' + match[1]
  const run = api(route)
  checkRetry(run,api(route + '/jobs').jobs,Number(match[1]))
  git('merge-base','--is-ancestor',run.head_sha,before)
  git('diff','--exit-code','--quiet',run.head_sha,'HEAD','--','.', ...controller.map(path=>':(exclude)' + path))
  return true
}

async function verify() {
  const env = process.env
  requireCheck(env.GITHUB_REPOSITORY === repo && env.GITHUB_EVENT_NAME === 'push' &&
    env.GITHUB_REF === 'refs/heads/testflight-1-0-1' && env.GITHUB_ACTOR === owner &&
    env.GITHUB_TRIGGERING_ACTOR === owner, 'Expected a release branch push from the owner')
  const before = env.PREVIOUS_REVISION
  requireCheck(/^[0-9a-f]{40}$/.test(before) && git('rev-parse','HEAD') === env.GITHUB_SHA, 'Invalid push')
  git('merge-base','--is-ancestor',before,'HEAD')
  const revision = git('rev-parse','refs/remotes/origin/ios')
  // Only the four release automation files may differ from tested iOS sources.
  git('diff','--exit-code','--quiet',revision,'HEAD','--','.', ...controller.map(path=>':(exclude)' + path))
  const previous = releaseVersion(git('show',before + ':' + project))
  const current = releaseVersion(git('show','HEAD:' + project))
  const changed = git('diff','--name-only',before,'HEAD','--',...controller)
  const upload = shouldUpload(previous, current, Boolean(changed)) || retryFailedRelease(before)
  const runs = api('actions/workflows/ios.yml/runs?branch=ios&event=push&per_page=1&head_sha=' + revision)
  const id = runs.workflow_runs[0]?.id
  requireCheck(Number.isSafeInteger(id), 'No iOS test run for this commit')
  const route = 'actions/runs/' + id
  for (let n=0; n<80; n++) {
    if (checkRun(api(route),revision)) {
      checkSteps(api(route + '/jobs').jobs)
      const message = 'Verified iOS ' + revision + ' in run ' + id + ' for ' + current.version +
        ' (' + current.build + '). ' + (upload ? 'Eligible for internal TestFlight.' : 'Unchanged build number. No upload.')
      console.log(message)
      appendFileSync(env.GITHUB_STEP_SUMMARY,message + '\n')
      appendFileSync(env.GITHUB_OUTPUT,['revision=' + revision,'build=' + current.build,
        'version=' + current.version,'upload=' + upload,''].join('\n'))
      return
    }
    await sleep(15000)
  }
  throw new Error('Timed out waiting for native CI')
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  await verify()
}
