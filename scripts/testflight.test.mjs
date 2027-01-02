import {test} from 'node:test'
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
  const id=await preflight(config,async (url, init)=>{
    assert.equal(url.origin,'https://api.appstoreconnect.apple.com')
    assert.equal(init.redirect,'error')
    assert.equal(init.method,'GET')
    if(url.pathname==='/v1/apps'){
      assert.equal(url.searchParams.get('filter[bundleId]'),app.attributes.bundleId)
      return Response.json({data:[app]})
    }
    assert.equal(url.pathname,'/v1/builds')
    assert.equal(url.searchParams.get('filter[app]'),app.id)
    assert.equal(url.searchParams.get('filter[version]'),'2')
    return Response.json({data:[]})
  })
  assert.equal(id,app.id)
})
test('wrong team, ambiguous record and invalid response stop the release',async ()=>{
  for(const data of [[], [app,app], [{id:'42',attributes:{bundleId:'wrong'}}],null]){
    await assert.rejects(preflight(config, async ()=>Response.json({data})))
  }
})
test('duplicate builds and failed Apple lookups stop before upload', async ()=>{
  await assert.rejects(preflight(config,async ()=>Response.json({data:[app]})), /already exists/)
  await assert.rejects(preflight(config,async ()=>new Response('',{status:403})), /403/)
})
