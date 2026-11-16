// Real controller/provider, simulated time/transport. No LAN writes or household routines.
const assert=require('node:assert/strict');
const {screen,payload,up,source}=require('./test-wake.cjs');
let n=0;
async function test(name,fn,opts){const s=screen(opts);try{await fn(s);await new Promise(resolve=>setImmediate(resolve));console.log('PASS',name);n++;}finally{s.stop();}}
function recover(s,extra={}){s.model.alarm={...payload(s),state:'up',launch_at:new Date(s.O.wake.now()).toISOString(),up_at:new Date(s.O.wake.now()).toISOString(),...extra};s.O.data.emit('all');}
(async()=>{
 await test('Default closes exactly two hours after liftoff; reconnect and Up do not extend',s=>{
  const at=s.O.wake.now()-3600000;recover(s,{launch_at:new Date(at).toISOString()});assert(s.A.brief);
  s.clock.tick(3599999);assert(s.A.brief);s.O.data.emit('all');s.clock.tick(1);assert(!s.A.brief);
  s.event({...s.model.alarm,action:'up'});assert(!s.A.brief);
 });
 await test('Every shared duration has an exact boundary, including local noon',s=>{
  const at=Date.parse('2026-11-14T09:00:00-05:00');
  for(const [h,expected]of [['1',10],['2',11],['3',12],['noon',12]])assert.equal(new Date(s.O.wake.briefingEnd({launch_at:new Date(at).toISOString()},h)).getHours(),expected);
  for(const invalid of [null,undefined,'',0,1,2,3,4,'0','unknown','unavailable'])assert.equal(s.O.wake.briefingHours(invalid),'2');
 });
 await test('Shared helper change reschedules against original wake, including immediate expiry',s=>{
  s.O.data.state.briefing={hours:'3',available:true};recover(s);s.clock.tick(3600001);assert(s.A.brief);
  s.O.data.state.briefing.hours='1';s.O.data.emit('all');assert(!s.A.brief);
 });
 await test('Timed late-wake briefing survives HA noon reset, then ends at original deadline',s=>{
  recover(s);s.clock.tick(30*60000);s.model.alarm={...s.model.alarm,state:'idle'};s.O.data.emit('all');assert(s.A.brief);assert.equal(s.A.alarm.state,'up');
  s.clock.tick(90*60000-1);assert(s.A.brief);s.clock.tick(1);assert(!s.A.brief);
 },{now:Date.parse('2026-11-14T11:30:00-05:00')});
 await test('Restart after noon recovers unexpired timed briefing from persistent HA timestamps',s=>{
  recover(s,{state:'idle',launch_at:'2026-11-14T11:30:00-05:00',up_at:'2026-11-14T11:35:00-05:00'});assert(s.A.brief);
  s.clock.tick(30*60000);assert(!s.A.brief);
 },{now:Date.parse('2026-11-14T13:00:00-05:00')});
 await test('Until-noon choice expires at noon, including recovery; Back to bed stays before noon',s=>{
  s.O.data.state.briefing={hours:'noon',available:true};recover(s);assert(s.w.document.querySelector('[data-act="back_to_bed"]'));
  s.clock.tick(60000);assert(!s.A.brief);s.model.alarm={...s.model.alarm,state:'idle'};s.O.data.emit('all');assert(!s.A.brief);
 },{now:Date.parse('2026-11-14T11:59:00-05:00')});
 await test('Done dismissal survives app restart for that alarm ID',s=>{
  recover(s);assert(!s.A.brief);recover(s,{alarm_id:'new-morning'});assert(s.A.brief);
  s.w.document.querySelector('[data-act="brief.dismiss"]').click();assert(!s.A.brief);assert.equal(s.O.store.get('briefingDismissed'), 'new-morning');
 },{dismissed:'2026-11-14T07:45'});
 await test('Expired Up/ringing recovery stays Home and leaves input available',s=>{
  recover(s,{launch_at:new Date(s.O.wake.now()-3*3600000).toISOString()});assert(!s.A.brief);
  s.model.alarm={...s.model.alarm,state:'ringing'};s.O.data.emit('all');assert(!s.A.brief);
  s.w.document.querySelector('[data-act="settings"]').click();assert(s.A.settings);
 });
 await test('Settings offers shared 1h/2h/3h/noon and updates confirmed HA state only',async s=>{
  s.O.data.state.briefing={hours:'2',available:true};s.w.document.querySelector('[data-act="settings"]').click();
  const buttons=s.w.document.querySelectorAll('[data-act="briefing.hours"]');assert.equal(buttons.length,4);assert.equal(s.w.document.querySelector('[data-fid="briefing-hours-2"]').className,'on');
  s.w.document.querySelector('[data-fid="briefing-hours-3"]').click();await Promise.resolve();assert.equal(s.calls.at(-1)[0],'briefing.hours');assert.equal(s.calls.at(-1)[1].hours,'3');assert.equal(s.O.data.state.briefing.hours,'2');
 });
 await test('Provider writes only shared helper; invalid/offline/failure propagates',async s=>{
  s.w.eval(source('data.js'));const P=s.O.data.providers.HomeAssistantProvider,p=Object.create(P.prototype),sent=[];p.hub={state:{}};p.status={connected:true};p.states={'input_select.briefing_hours':{state:'2'},'input_number.briefing_hours':{state:'0'}};p.send=m=>{sent.push(m);return Promise.resolve();};
  await p.call('briefing.hours',{hours:'noon'});assert.equal(sent.length,1);assert.equal(sent[0].domain,'input_select');assert.equal(sent[0].target.entity_id,'input_select.briefing_hours');assert.equal(sent[0].service_data.option,'noon');assert.equal(p.states['input_select.briefing_hours'].state,'2');
  await assert.rejects(p.call('briefing.hours',{hours:4}),/Invalid/);p.send=()=>Promise.reject(Error('refused'));await assert.rejects(p.call('briefing.hours',{hours:'1'}),/refused/);p.status.connected=false;await assert.rejects(p.call('briefing.hours',{hours:'1'}),/offline/);
 });
 await test('Only the exact select helper is read; missing select locks editing even if an old numeric helper remains',async s=>{
  s.w.eval(source('data.js'));const P=s.O.data.providers.HomeAssistantProvider,p=Object.create(P.prototype);p.status={connected:true};p.states={'input_number.briefing_hours':{state:'0'}};p.hub={state:{}};let writes=0;p.send=()=>{writes++;return Promise.resolve();};
  assert.equal(p.briefingModel().hours,'2');assert(!p.briefingModel().available);await assert.rejects(p.call('briefing.hours',{hours:'noon'}),/unavailable/);assert.equal(writes,0);
  for(const option of ['1','2','3','noon']){p.states['input_select.briefing_hours']={state:option};assert.equal(p.briefingModel().hours,option);await p.call('briefing.hours',{hours:option});}
  for(const invalid of [0,1,2,3,'0','4','until noon'])await assert.rejects(p.call('briefing.hours',{hours:invalid}),/Invalid/);
 });
 await test('Apple TV Home handoff retains now-playing title, Back to Apple TV and Resume',s=>{
  s.w.eval(source('js/views.js'));s.O.data.state.handoff={hasMedia:true,asleep:false,active:true,title:'A programme',app:'YouTube',state:'playing'};
  const host=s.w.document.createElement('div');host.innerHTML=s.O.views.tiles.handoff.render();
  assert.match(host.textContent,/A programme/);assert.match(host.textContent,/Back to Apple TV/);assert.match(host.textContent,/Resume/);
  assert(host.querySelector('[data-act="tv.back"][data-focus]'));assert(host.querySelector('[data-act="tv.resume"][data-focus]'));assert.equal(s.calls.length,0);
 });
 await test('Up during countdown also survives noon without granting time after Up',s=>{
  recover(s,{state:'idle',launch_at:'2026-11-14T11:40:00-05:00',count_at:'2026-11-14T11:30:00-05:00',up_at:'2026-11-14T11:35:00-05:00'});assert(s.A.brief);
  s.clock.tick(40*60000);assert(!s.A.brief);
 },{now:Date.parse('2026-11-14T13:00:00-05:00')});
 console.log(n+' shared briefing checks passed, plus 19 wake regressions. No household commands.');
})().catch(e=>{console.error(e);process.exitCode=1;});
