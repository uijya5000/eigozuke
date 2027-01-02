import {test} from 'node:test'
import {readFileSync} from 'node:fs'
import {releaseVersion,shouldUpload,checkRun,checkSteps} from './release-gate.mjs'
import assert from 'node:assert/strict'
import {generateKeyPairSync} from 'node:crypto'
import {preflight, signingInfo, options} from './testflight.mjs'

const key = generateKeyPairSync('ec', {namedCurve:'prime256v1'}).privateKey
const fixture = ['ABCDEFGHIJ','00000000-0000-0000-0000-000000000000','0123456789',
                 key.export({type:'pkcs8', format:'pem'})].join('\n')
const config = signingInfo(Buffer.from(fixture).toString('base64'))
const app = {id:'42', attributes:{bundleId:'com.uijya5000.eigozuke'}}
test('no upload when distribution key is missing', ()=>{
  assert.throws(()=>signingInfo(), /Missing/)
})
test('only internal TestFlight, automatic signing, immutable build number', ()=>{
  const p=options('demo')
  assert.equal(p.signingStyle,'automatic')
  assert.equal(p.testFlightInternalTestingOnly,true)
  assert.equal(p.destination,'upload')
  assert.equal(p.manageAppVersionAndBuildNumber,false)
})
test('preflight uses read-only Apple endpoints for this existing app', async ()=>{
  const id=await preflight(config,'12',async (url, init)=>{
    assert.equal(url.origin,'https://api.appstoreconnect.apple.com')
    assert.equal(init.redirect,'error')
    assert.equal(init.method,'GET')
    if(url.pathname==='/v1/apps'){
      assert.equal(url.searchParams.get('filter[bundleId]'),app.attributes.bundleId)
      return Response.json({data:[app]})
    }
    assert.equal(url.pathname,'/v1/builds')
    assert.equal(url.searchParams.get('filter[app]'),app.id)
    assert.equal(url.searchParams.get('filter[version]'),'12')
    return Response.json({data:[]})
  })
  assert.equal(id,app.id)
})
test('wrong team, ambiguous record and invalid response stop the release',async ()=>{
  for(const data of [[], [app,app], [{id:'42',attributes:{bundleId:'wrong'}}],null]){
    await assert.rejects(preflight(config,'12', async ()=>Response.json({data})))
  }
})
test('duplicate builds and failed Apple lookups stop before upload', async ()=>{
  await assert.rejects(preflight(config,'12',async ()=>Response.json({data:[app]})), /already exists/)
  await assert.rejects(preflight(config,'12',async ()=>new Response('',{status:403})), /403/)
})
test('never queries Apple for a malformed or missing number', async ()=>{
  for (const input of [undefined,'','0','02','-1','1.0','2\nVER=3']) {
    await assert.rejects(preflight(config,input,()=>assert.fail()), /invalid TestFlight/)
  }
})
test('app, widget and test targets must agree on the version and build', ()=>{
  const text=readFileSync('Eigozuke.xcodeproj/project.pbxproj','utf8')
  const {build,version}=releaseVersion(text)
  assert.ok(Number(build)>0 && version)
  assert.throws(()=>releaseVersion(text.replace(/CURRENT_PROJECT_VERSION = \d+;/,'CURRENT_PROJECT_VERSION = 0;')))
  assert.throws(()=>releaseVersion(text.replace(/MARKETING_VERSION = [^;]+;/,'')))
  assert.throws(()=>releaseVersion(text.replaceAll('CURRENT_PROJECT_VERSION = ' + build + ';','CURRENT_PROJECT_VERSION = 01;')))
})
test('only a new build, independent of workflow edits, advances to signing', ()=>{
  const old={build:'9'}, next={build:'10'}
  assert.equal(shouldUpload(old,old,true),false)
  assert.equal(shouldUpload(next,next,false),false)
  assert.equal(shouldUpload(old,next,false),true)
  assert.throws(()=>shouldUpload(old,next,true))
  assert.throws(()=>shouldUpload(next,old,false))
})
test('only owner CI on the same ios push and matching workflow can pass', ()=>{
  const run={head_sha:'abc',head_branch:'ios',event:'push',path:'.github/workflows/ios.yml',
    head_repository:{full_name:'uijya5000/eigozuke'},actor:{login:'uijya5000'},
    triggering_actor:{login:'uijya5000'},id:123,status:'completed',conclusion:'success'}
  assert.equal(checkRun(run,'abc'),true)
  assert.equal(checkRun({...run,status:'in_progress'},'abc'),false)
  for (const value of [{head_sha:'def'},{event:'pull_request'},{head_branch:'main'},
    {path:'.github/workflows/other.yml'},{head_repository:{full_name:'somebody/eigozuke'}},
    {actor:{login:'someone'}},{triggering_actor:{login:'someone'}},{conclusion:'skipped'},
    {conclusion:'failure'},{conclusion:'cancelled'}]) {
    assert.throws(()=>checkRun({...run,...value},'abc'))
  }
})
test('both a successful build and real simulator steps are mandatory', ()=>{
  const steps=['Build the iPhone app without signing','Launch the SwiftUI app and capture the listening screen',
               'Run the hosted tests'].map(name=>({name,conclusion:'success'}))
  const job={name:'verify',conclusion:'success',steps}
  assert.doesNotThrow(()=>checkSteps([job]))
  assert.throws(()=>checkSteps([]))
  assert.throws(()=>checkSteps([{...job,steps:steps.slice(1)}]))
  steps[2].conclusion='skipped'
  assert.throws(()=>checkSteps([job]))
})
