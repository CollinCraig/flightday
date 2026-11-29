const fs=require('fs'),assert=require('assert/strict'),{JSDOM}=require('jsdom'),path=require('path');
const root=path.resolve(__dirname,'..');let count=0;const check=(name,fn)=>{fn();count++;console.log('PASS '+name);};
function setup(options={}){const dom=new JSDOM('<body></body>',{url:'http://example.test/?mode=panel&onboarding_timer=1',runScripts:'outside-only',pretendToBeVisual:true}),w=dom.window;for(const f of ['js/config.js','js/roles.js','js/qr.js','js/onboarding/copy.js','js/onboarding/transport.js','js/onboarding/integrations.js','js/onboarding/flow.js','test/onboarding/fake-v3.js'])w.eval(fs.readFileSync(path.join(root,f),'utf8'));const t=new w.FakeOnboardingV3(w.OW,options),f=new w.OW.onboarding.Flow(t);f.pairChosen=true;f.mount();return {w,t,f,stop:()=>{f.stop();clearInterval(f.overlayTimer);dom.window.close();}};}
(async()=>{
for(const options of [{},{revision:3},{principal:'user'},{principal:'screen',setupComplete:true},{bedroom:true}]){const s=setup(options),{f,t,w}=s;try{await f.act('connect');f.t.url=t.url;f.go(3);await new Promise(r=>setImmediate(r));await f.poll(f.epoch);if(f.step===4)f.go(5);check('paired '+JSON.stringify(options),()=>{assert.equal(f.step,5);assert(t.stored);assert(t.calls.some(c=>c.type==='pair/poll'&&c.secretMatches));assert(!w.localStorage.getItem('flightday.onboarding.v1').includes('secret'));});await f.act('screen');if(f.step===6){await new Promise(r=>setImmediate(r));await f.act('skipRoles');check('Skip writes defaults once in API form',()=>assert.equal(t.calls.filter(c=>c.type==='flightday/config/update'&&c.patch.roles).length,1));await f.act('wake');check('21 schedule values written',()=>assert.equal(t.calls.filter(c=>c.type==='flightday/action'&&c.action==='set'&&!c.data.key.startsWith('screen_')).length,21));}check('Done reached',()=>assert.equal(f.step,8));const before=t.calls.length;await f.act('preview');if(options.bedroom)check('bedroom preview has no HA call',()=>assert.equal(t.calls.length,before));if(options.principal){await f.act('readonly');await f.act('readonlyNext');check('Non-admin settings are read-only',()=>{assert(f.readonly);assert.equal(t.calls.filter(c=>c.type==='flightday/config/update').length,0);});}check('local timer rendered',()=>assert(w.document.querySelector('.ob-timer')));}finally{s.stop();}}
const s=setup();try{for(const code of ['not_local','cancelled','redirect_failed','local_only','denied','code_used','rate_limited','unreachable','revision_conflict','credential_storage_unavailable']){s.f.showError({code});check('error copy '+code,()=>assert(s.f.el.querySelector('[role=alert]').textContent.length>0));}check('host normalization',()=>assert.equal(s.w.OW.onboardingTransport.normalize('ha.local'),'http://ha.local:8123'));check('URL secrets refused',()=>assert.throws(()=>s.w.OW.onboardingTransport.normalize('http://user:password@ha.local')));}finally{s.stop();}
const g=setup();try{g.f.go(3);await new Promise(r=>setImmediate(r));g.f.pairing.expires_at=new Date(0).toISOString();const before=g.t.calls.filter(c=>c.type==='pair/start').length;await g.f.poll(g.f.epoch);await new Promise(r=>setImmediate(r));check('Expired code renews automatically',()=>assert.equal(g.t.calls.filter(c=>c.type==='pair/start').length,before+1));await g.f.act('home');check('Home completes and removes setup',()=>{assert(!g.f.el.isConnected);assert(g.w.OW.config.get('onboarding.complete'));});await g.w.OW.onboarding.start();check('Completed setup stays hidden',()=>assert.equal(g.w.document.querySelectorAll('#onboarding').length,0));g.w.OW.config.set('onboarding.complete',false);g.w.OW.config.set('house',g.t.model.config);await g.w.OW.onboarding.start();check('Configured house bypasses onboarding',()=>assert.equal(g.w.document.querySelectorAll('#onboarding').length,0));g.w.OW.config.set('house',null);g.w.OW.config.set('ha.url','http://192.0.2.41:8123');g.w.OW.config.set('ha.token','synthetic-test-only');await g.w.OW.onboarding.start();check('Existing credential setup bypasses onboarding',()=>assert.equal(g.w.document.querySelectorAll('#onboarding').length,0));}finally{g.stop();}
const standalone = setup();
try {
 standalone.f.step = 4;
 let requests = 0;
 standalone.f.t.request = async () => { requests++; return {}; };
 await standalone.f.check(standalone.f.epoch);
 check('Hosted standalone setup bypasses the Home Assistant capability check', () => {
  assert.equal(requests, 0);
  assert(!standalone.f.ok);
 });
} finally { standalone.stop(); }
for(const [minimum,compatible] of [[2,true],[3,false],[undefined,true],[null,true],['3',true],[2.5,true]]){const s=setup();try{
 // This matrix exercises the Home Assistant integration setup surface.
 s.w.FlightDayHostedStandalone = false;
 s.f.step=4;s.f.ok=false;s.f.t.request=async()=>({contract:3,min_client_level:minimum,min_client:{web:'9999'}});await s.f.check(s.f.epoch);
 check('Setup capability gate '+JSON.stringify(minimum),()=>assert.equal(!!s.f.ok,compatible));
 }finally{s.stop();}}
console.log('TOTAL '+count);
})().catch(e=>{console.error(e);process.exitCode=1;});
