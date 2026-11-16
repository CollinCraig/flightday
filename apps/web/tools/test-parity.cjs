/* Functional parity regressions. No network or hardware; uses the real controller and views. */
const assert = require('node:assert/strict');
const {screen, launch, source} = require('./test-wake.cjs');
let n = 0;
function test(name, fn, options) { const s = screen(options); try { fn(s); n++; console.log('PASS',name); } finally { s.stop(); } }
test('PW-1 ringing panel has exactly one actionable row, one mute line and touch hint', s => {
  s.model.muted = true;
  launch(s,{launch_at:new Date(s.O.nowMs()+1000).toISOString(),duration_s:1});
  s.clock.tick(10000);
  const d=s.w.document, header=d.querySelector('.b2-head');
  assert(s.A.brief); assert(d.getElementById('alarmControls').hidden);
  assert.equal(d.querySelectorAll('.b2-head [data-act="alarm.snooze"]').length,1);
  assert.equal(d.querySelectorAll('.b2-head [data-hold="alarm.scrub"]').length,1);
  assert.equal((d.getElementById('liftoff').textContent.match(/muted · the lights will still rise/g)||[]).length,1);
  assert.match(header.textContent,/Snooze 10 min/); assert.match(header.textContent,/Hold Scrub to call off the morning/);
  assert(!header.textContent.includes('hold OK'));
  d.querySelector('[data-act="alarm.snooze"]').click();
  assert.equal(s.calls.at(-1)[0],'alarm.snooze');
},{mode:'panel'});
test('PW-1 ringing remote header remains actionable with bottom strip hidden', s => {
  launch(s,{launch_at:new Date(s.O.nowMs()+1000).toISOString(),duration_s:1});s.clock.tick(10000);
  assert.match(s.w.document.querySelector('.b2-head').textContent,/Back = Snooze · hold OK = I'm up/);
  s.key('Enter');s.w.document.dispatchEvent(new s.w.KeyboardEvent('keyup',{key:'Enter',bubbles:true}));
  assert.equal(s.calls.at(-1)[0],'alarm.snooze');
});
test('PW-8 Apple legacy tile list preserves all known tiles after repeated pulls', s => {
  s.w.eval(source('js/views.js'));
  s.O.views.update=()=>{};
  s.O.hub = {prefs:{screens:{'demo-living-screen':{homeTiles:['launch','weather','today','due','sleep','scenes','limits','orbit','wire','manifest','unknown']}}}};
  s.A.pullPrefs();s.A.pullPrefs();
  const p=s.O.views.homePrefs();
  for(const id of ['hero','quick','playingNow','alerts']) {assert(p.order.includes(id));assert(!p.hidden.includes(id));}
  assert.equal(new Set(p.order).size,9);assert(!p.order.includes('manifest'));
});
test('PW-13 countdown matches glossary and boundaries', s => {
  const rows=[[((3*24+19)*3600)*1000,false,'T-3d 19h'],[(11*3600+39*60+19)*1000,false,'T-11:39:19'],[252000,false,'T-04:12'],[9000,true,'T-0:09'],[-6000,false,'T+06'],[-726000,false,'T+12:06'],[-(5*3600+29*60+39)*1000,false,'T+5:29:39'],[86400000,false,'T-1d 0h'],[3600000,false,'T-01:00:00'],[60000,false,'T-01:00'],[0,true,'T-0:00']];
  for(const [ms,alarm,want] of rows) assert.equal(s.O.fmt.count(ms,alarm),want);
});
test('PW-12 Today rolls at 20:00 and once last event ends, including the real Home tile', s => {
  s.w.eval(source('js/views.js'));s.O.data.state.calendar={available:true};s.O.data.state.tasks=[];
  const at=s.O.nowMs(), e={id:'today',title:'Today meeting',start:at-3600000,end:at+3600000,state:'now'}, t={id:'tomorrow',title:'Tomorrow meeting',start:at+86400000,end:at+90000000,state:'later'};
  const a={today:[e],tomorrow:[t],later:[],next:t,current:e};s.O.data.agenda=()=>a;
  assert.equal(s.O.agendaDay(a).label,'Today');
  e.end=at-1;assert.equal(s.O.agendaDay(a).label,'Tomorrow');assert.match(s.O.views.tiles.today.render(),/Tomorrow meeting/);assert(!s.O.views.tiles.today.render().includes('Today meeting'));
  e.end=at+86400000;s.clock.setSystemTime(new Date('2026-11-14T21:00:00-05:00'));
  assert.equal(s.O.views.tiles.today.title(),'Tomorrow');assert.equal(s.O.agendaDay(a).next.title,'Tomorrow meeting');
});
test('PW-11 Integrations rows link to the appropriate Settings fields',s=>{
  s.w.eval(source('js/views.js'));s.O.space.updated={};s.O.space.stale={};s.O.space.error={};s.O.space.via={};s.O.usage.source='none';
  s.O.views.missing=()=>['Lights'];
  const host=s.w.document.createElement('div');host.innerHTML=s.O.views.tiles.homelab.render();s.w.document.getElementById('v-status').append(host);
  const row=host.querySelector('[data-fid="connect-ha"]');assert.equal(row.tagName,'BUTTON');row.click();
  assert(s.A.settings);assert.equal(s.w.document.activeElement.dataset.cfg,'ha.url');
  assert.equal(s.O.views.tiles.usage.title,'Plan limits');
});

test('PW-6 Play/Pause toggles Ambient; night and alarm retain their controls',s=>{
 s.key('MediaPlayPause');assert(s.A.ambient);s.key('MediaPlayPause');assert(!s.A.ambient);
 s.nativeEvent('play-pause');assert(s.A.ambient);s.nativeEvent('play-pause');assert(!s.A.ambient);
 launch(s);s.key('MediaPlayPause');assert(!s.A.ambient);assert.equal(s.calls.length,0);s.key('MediaPlayPause');assert.equal(s.calls.at(-1)[0],'alarm.snooze');
});
test('PW-7 Developer rows require a deliberate version hold',s=>{
 s.w.document.querySelector('[data-act="settings"]').click();
 const settings=s.w.document.getElementById('settings');
 for(const text of ['Simulate launch','DEMO_KEY','Demo data','Sonos hook','not built yet'])assert(!settings.textContent.includes(text));
 settings.querySelector('[data-fid="settings-group-system"]').click();
 const version=settings.querySelector('[data-fid="set-version"]');s.O.focus.focus(version);s.key('Enter');s.clock.tick(699);assert(!s.A.developer);s.clock.tick(1);assert(s.A.developer);assert.match(settings.textContent,/Simulate launch/);
});
test('PW-5 Pure black preview shows the clock; a user key opens the guarded Goodnight controls',s=>{
 s.O.config.set('sleep.look','black');
 const button=s.w.document.createElement('button');button.dataset.act='night.preview';s.w.document.getElementById('stage').append(button);button.click();
 s.clock.tick(1200);assert(s.w.document.querySelector('.nt:not(.idle) [data-clock="hm"]'));assert(s.A.night.preview);
 s.key('Enter');assert(s.w.document.querySelector('[data-goodnight]'));assert.equal(s.calls.length,0);
});
test('PW-9 ambient Director has exact T-60 to T+20 boundaries; Hold excluded',s=>{
 const at=s.O.nowMs(),l={net:at,precise:true,status:'Go'};
 assert(!s.O.ambientDirectorWindow(l,at-3600001));assert(s.O.ambientDirectorWindow(l,at-3600000));assert(s.O.ambientDirectorWindow(l,at+1199999));assert(!s.O.ambientDirectorWindow(l,at+1200000));assert(!s.O.ambientDirectorWindow({...l,status:'Hold'},at));
});
test('PW-15 estimates require confirmed flight, expire at 9min; forecast missing/out-of-range is honest',s=>{
 s.w.eval(source('js/flight.js'));const F=s.O.flight,at=s.O.nowMs();
 assert.equal(F.estimate({status:'Go',net:at},at+1000),null);assert.equal(F.estimate({status:'In Flight',net:at},at+540001),null);
 const mid=F.estimate({status:'In Flight',net:at},at+150000);assert.equal(mid.altitude,80);assert.equal(mid.speed,8000);assert(mid.pitch>0&&mid.pitch<90);
 const h={time:[0,3600,7200],wind_speed_10m:[1,null,12],cloud_cover:[10,null,70],precipitation_probability:[0,null,30]};
 assert.equal(F.selectPad(h,3600000),null);assert.equal(F.selectPad(h,12000000),null);assert.equal(F.selectPad(h,7200000).rain,30);
});
test('PW-16 cameras retain the last-event still with no live action or dead tap hint',s=>{
 s.w.eval(source('js/views.js'));s.O.data.has=k=>k==='cameras';s.O.data.state.cameras=[{id:'camera.porch',slot:'front',name:'Porch',state:'idle',still:'/last-event.jpg',live:'/unverified-go2rtc'}];
 const html=s.O.views.tiles.camFront.render();assert.match(html,/last-event.jpg/);assert(!/data-act="cam.live"|tap for live|tap to retry/.test(html));assert.match(html,/Last-event still/);
});
test('PW-4 idle media falls back to a ticking next-launch slot; provider percentages are words',s=>{
 s.O.data.state.nowPlaying={state:'idle',room:'Bedroom'};s.O.space.launches=[{net:s.O.nowMs()+600000,precise:true}];
 s.O.usage.data={providers:[{label:'Claude',tone:'yel',weekly:{pct:88}}]};s.O.usage.level=p=>({pct:p.weekly.pct,level:'warn'});
 s.O.data.emit('status');const bar=s.w.document.getElementById('barRight');assert.match(bar.textContent,/Claude 88%/);assert(bar.querySelector('[data-cd]'));assert(!bar.textContent.includes('Bedroom'));
});
test('PW-9 ambient media moment exposes app and room, never the video title',s=>{
 s.O.data.state.nowPlaying={state:'playing',app:'YouTube',room:'Bedroom',title:'PRIVATE VIDEO TITLE',artist:'PRIVATE ARTIST'};
 s.key('MediaPlayPause');s.clock.tick(1);const moment=s.w.document.getElementById('acMoment').textContent;
 assert.match(moment,/YouTube · Bedroom/);assert(!/PRIVATE/.test(moment));
});
(async()=>{
 const s=screen();try{
  const patches=[];s.O.hub={enabled:()=>true,reachable:()=>true,prefs:{screens:{panel:{name:'Wall panel'},'demo-bedroom-screen':{name:'Bedroom TV',theme:'tokyo-night'}}},patchPrefs:async patch=>{patches.push(patch);}};
  s.O.config.set('wallhub.token','unit-test-token');
  s.w.document.querySelector('[data-act="settings"]').click();s.w.document.querySelector('[data-act="screens.select"][data-arg="demo-bedroom-screen"]').click();
  const change=[...s.w.document.querySelectorAll('[data-act="screens.set"]')].find(el=>{const [id,k,v]=JSON.parse(el.dataset.arg);return id==='demo-bedroom-screen'&&k==='theme'&&v==='starship';});
  change.click();await new Promise(resolve=>setImmediate(resolve));
  assert.equal(JSON.stringify(patches[0]),JSON.stringify({screens:{'demo-bedroom-screen':{theme:'starship'}}}));
  const forget=s.w.document.querySelector('[data-fid="forget-demo-bedroom-screen"]');s.O.focus.focus(forget);s.key('Enter');s.clock.tick(699);assert.equal(patches.length,1);s.clock.tick(1);await new Promise(resolve=>setImmediate(resolve));
  assert.equal(JSON.stringify(patches[1]),JSON.stringify({screens:{'demo-bedroom-screen':null}}));console.log('PASS PW-14 remote setting patches one key; 700ms forget patches only that screen');console.log((n+1)+' parity checks passed (plus the 19 wake checks).');
 }finally{s.stop();}
})().catch(e=>{console.error(e);process.exitCode=1;});
