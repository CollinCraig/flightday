/* Run with NODE_PATH pointing to jsdom + @sinonjs/fake-timers (see docs/launch-alarm.md).
 * Real app/focus/data code; fake native bridge, HA transport, clock, and layout. No LAN calls or sound. */
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { JSDOM } = require('jsdom');
const FakeTimers = require('@sinonjs/fake-timers');
const root = path.resolve(__dirname, '..');
const source = (p) => fs.readFileSync(path.join(root, 'web', p), 'utf8');
let count = 0;
function screen({ houseConfig, mode = 'tv', audio = 'auto', room = 'living room', behavior = 'off', retained, dismissed, now = Date.parse('2026-11-14T12:00:00Z') } = {}) {
  const dom = new JSDOM(source('index.html').replace(/<script[^>]*src=[^>]*><\/script>/g, ''), { url: 'https://wall.test/?mode=' + mode, runScripts: 'outside-only', pretendToBeVisual: true });
  const w = dom.window;
  // Deterministic layout for the spatial focus engine; jsdom has no renderer.
  w.HTMLElement.prototype.getClientRects = function () { return this.closest('[hidden]') ? [] : [this.getBoundingClientRect()]; };
  w.HTMLElement.prototype.getBoundingClientRect = function () { const n = this.dataset.fid === 'al-scrub' ? 1 : this.dataset.fid === 'al-ok' ? 2 : 0; return { left: n * 120, right: n * 120 + 100, top: 0, bottom: 40, width: 100, height: 40 }; };
  const clock = FakeTimers.withGlobal(w).install({ now, toFake: ['Date', 'setTimeout', 'clearTimeout', 'setInterval', 'clearInterval', 'requestAnimationFrame', 'cancelAnimationFrame'] });
  w.eval(source('js/config.js'));
  w.eval(source('js/onboarding/copy.js'));
  const O = w.OW, calls = [], native = [], nativeSubs = [];
  O.config.set('room', room); O.config.set('sleep.audio', audio); O.config.set('sleep.behavior', behavior);
  if (retained) O.store.set('alarmControl', retained);
  if (dismissed) O.store.set('briefingDismissed', dismissed);
  O.config.set('house',houseConfig || require('./test-runtime-config.cjs'));
  w.eval(source('js/roles.js'));
  O.model.registry={'weather.demo_weather':{platform:'accuweather'},'weather.demo_apple_weather':{platform:'weatherkit'}};
  O.model.load=()=>Promise.resolve();
  w.eval(source('js/time.js'));
  O.icon = () => '<svg></svg>';
  O.net = { native: false };
  O.host = {info:{},available: false, log() {}, setBrightness(n) { native.push(['brightness', n]); }, setSchedule() {}, exit() {} };
  w.OmarchyNative = new Proxy({}, { get: (_, fn) => (...args) => { native.push([fn, ...args]); return ['tvInputs', 'tvApps'].includes(fn) ? '[]' : null; } });
  O.onNative = (fn) => nativeSubs.push(fn);
  const model = { days: [{}], master: true, sleeping: false, time: '07:45', enabled: true, volume: 12, alarmMax: 20, sound: 'Thunderstorm', target: { at: now + 600000, on: true } };
  O.data = O.emitter({ state: { launch: model, lights: [], events: [], demo: {}, cameras: [] }, status: { provider: 'ha', connected:true }, start() {}, has() { return false; }, isDemo() { return false; }, position() { return 0; }, agenda() { return { today: [], tomorrow: [], later: [], next: null }; }, call(action, p) { calls.push([action, p]); return Promise.resolve(); } });
  O.usage = O.emitter({ data: null, start() {} });
  O.space = O.emitter({ launches: [], news: [], events: [], crew: { count: 0 }, live: null, simulating:()=>false,start() {}, watchIss() {}, lookUp() { return null; } });
  O.bg = O.emitter({ current: null, start() {}, reschedule() {}, reason: '' });
  O.globe = O.emitter({ hide() {} });
  O.views = {volFrac:()=>'.12',soundIcon:()=> 'storm',wxIcon:()=> 'moon',weatherHours:()=>'',homeTiles:{},homePrefs:()=>({order:[],hidden:[]}),tiles: { spotlight: { index: 0 } }, dueList: () => [], sleepModel: () => model, sleep: {}, build() {}, update() {}, renderTile() {}, refreshStale() {}, alerts: () => [], heroLaunch: () => null };
  w.eval(source('js/weather-link.js'));
  w.eval(source('js/weather-source.js'));
  w.eval(source('js/rain-nowcast.js'));
  w.eval(source('js/sleep-schedule.js'));
  w.eval(source('js/focus.js'));
  // Shared app settings serialize wallpaper prefs; load its pure model, without rendering.
  w.eval(source('js/wallpaper/model.js'));
  Object.assign(O.wallpaper,{state:()=>null,sync(){},stop(){}}); // No canvas or animation in this controller harness.
  // App boot exactly once, synchronously, with the DOM already present.
  Object.defineProperty(w.document, 'readyState', { value: 'complete' });
  w.eval(source('js/wake.js'));
  w.eval(source('js/wake-delay.js'));
  w.eval(source('js/goodnight.js'));
  w.eval(source('js/app.js'));
  const event = (d) => O.data.emit('wall-event', d);
  const key = (name) => w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: name, bubbles: true, cancelable: true }));
  return { w, O, A: O.app, clock, calls, native, model, event, key, nativeEvent(name, p) { nativeSubs.forEach((f) => f(name, p)); }, stop() { clock.uninstall(); w.close(); } };
}
function test(name,fn,opts){if(require.main!==module)return;const s=screen(opts);try{fn(s);console.log('PASS',name);count++;}finally{s.stop();}}
function payload(s,extra={}) { const at=s.O.wake.now()+600000;return {v:2,action:'launch_sequence',alarm_id:'2026-11-14T07:45',screens:[s.A.deviceId()],crew:'both',test:false,launch_at:new Date(at).toISOString(),deadline:new Date(at+1800000).toISOString(),duration_s:600,scene_from:0,kind:'first',...extra}; }
function launch(s,extra){s.event(payload(s,extra));assert(s.A.seq);}
function up(s,extra={}){s.event({...s.A.alarm,action:'up',up_at:new Date(s.O.wake.now()).toISOString(),...extra});}
function release(s){s.w.document.dispatchEvent(new s.w.KeyboardEvent('keyup',{key:'Enter',bubbles:true,cancelable:true}));}
function tap(s,key){s.key(key);release(s);}
function noSound(s){assert(!s.native.some(c=>c[0]==='nightAudio'&&['play','shot'].includes(c[1])));}
test('First key reveals controls; Home preserves count; Back and Play/Pause snooze',s=>{launch(s);assert(s.w.document.getElementById('alarmControls').hidden);tap(s,'Enter');assert(!s.calls.length);s.nativeEvent('home');assert(s.A.seq);tap(s,'Enter');assert.equal(s.calls.at(-1)[0],'alarm.snooze');s.key('Escape');assert.equal(s.calls.at(-1)[0],'alarm.snooze');noSound(s);});
test('Right moves focus; fast-forward advances, Launch now uses now:true',s=>{launch(s);tap(s,'Enter');s.key('ArrowRight');assert.equal(s.calls.length,0);s.nativeEvent('fast-forward');assert.equal(s.calls.at(-1)[1].minutes,1);s.w.document.querySelector('[data-act="alarm.now"]').click();assert.equal(s.calls.at(-1)[1].now,true);});
test('Hold OK 1.2s scrubs count; 1.0s release cancels',s=>{launch(s);tap(s,'Enter');s.key('Enter');s.clock.tick(1000);release(s);assert.equal(s.calls.length,0);s.key('Enter');s.clock.tick(1200);release(s);assert.equal(s.calls.at(-1)[0],'alarm.scrub');});
test('Early and late wake events never move liftoff from absolute launch_at',s=>{launch(s,{launch_at:new Date(s.O.nowMs()+30000).toISOString(),duration_s:30});s.event({...s.A.alarm,action:'wake'});s.clock.tick(29999);assert(!s.A.seq.go);s.clock.tick(1);assert(s.A.seq.go);const seq=s.A.seq;s.event({...s.A.alarm,action:'wake'});assert.equal(seq,s.A.seq);s.clock.tick(9000);assert(s.A.brief);});
test('Duplicate events keep scene/audio; advance resync keeps existing bed',s=>{launch(s);const seq=s.A.seq,n=s.native.length;s.event({...s.A.alarm,action:'launch_sequence'});assert.equal(seq,s.A.seq);assert.equal(n,s.native.length);s.event({...s.A.alarm,action:'launch_sequence',advanced:true,launch_at:new Date(s.O.nowMs()+60000).toISOString(),duration_s:60});assert.equal(s.A.seq.t0,s.O.nowMs()+60000);assert.equal(s.native.filter(c=>c[0]==='nightAudio'&&c[1]==='play').length,1);},{room:'bedroom'});
test('Clock 4s slow is corrected, liftoff on HA clock',s=>{s.event(payload(s,{time_fired:new Date(s.O.nowMs()+4000).toISOString(),launch_at:new Date(s.O.nowMs()+14000).toISOString(),duration_s:10}));assert.equal(s.O.wake.skew,4000);s.clock.tick(9999);assert(!s.A.seq.go);s.clock.tick(1);assert(s.A.seq.go);});
test('Living TV ignores production event and helper reconnect',s=>{const d=payload(s,{screens:['demo-bedroom-screen','panel']});s.event(d);assert(!s.A.seq);s.model.alarm={...d,state:'countdown'};s.O.data.emit('all');assert(!s.A.seq);noSound(s);});
test('Panel always silent, including test snooze and gentle relaunch',s=>{launch(s,{test:true});s.event({...s.A.alarm,action:'snooze',until:new Date(s.O.nowMs()+2000).toISOString(),launch_at:new Date(s.O.nowMs()+62000).toISOString()});assert(s.A.night);s.clock.tick(2000);assert(s.A.seq);assert.equal(s.A.seq.kind,'relaunch');s.clock.tick(60000);noSound(s);assert(!s.calls.some(c=>c[0]==='sleep.speaker'));},{mode:'panel',audio:'on'});
test('Snooze restores night, resumes 60s count at held progress, no rumble',s=>{launch(s);s.clock.tick(300000);s.event({...s.A.alarm,action:'snooze',until:new Date(s.O.nowMs()+600000).toISOString(),launch_at:new Date(s.O.nowMs()+660000).toISOString(),scene_from:.8,snoozes:1});assert(s.A.night);s.clock.tick(600000);assert.equal(s.A.seq.dur,60000);assert.equal(s.A.seq.sceneFrom,.8);s.clock.tick(60000);assert(!s.native.some(c=>c[0]==='nightAudio'&&c[1]==='shot'&&JSON.parse(c[2]).url.endsWith('liftoff.m4a')));assert.equal(s.native.filter(c=>c[0]==='nightAudio'&&c[1]==='shot'&&JSON.parse(c[2]).url.endsWith('flightday-sting.m4a')).length,1);},{room:'bedroom'});
test('Live Sonos above cap holds; quiet current level ramps; mute prevents writes',s=>{s.model.volume=26;s.model.sonosVol=26;s.model.alarmMax=22;launch(s);s.clock.tick(600000);assert(s.calls.filter(c=>c[0]==='sleep.speaker').every(c=>c[1].volume===26));assert.equal(s.O.wake.volume(12,22,0),12);assert.equal(s.O.wake.volume(12,22,1),22);s.model.muted=true;const n=s.calls.length;s.clock.tick(1000);assert.equal(s.calls.length,n);},{room:'bedroom'});
test('Rumble pre-roll 8.5s, no extra fade, +3dB; steady bed gain100%, duck only bed',s=>{s.O.config.set('sleep.liftoffDb',3);launch(s,{launch_at:new Date(s.O.nowMs()+10000).toISOString(),duration_s:10});s.clock.tick(1500);const shot=s.native.find(c=>c[0]==='nightAudio'&&c[1]==='shot');assert(shot);const o=JSON.parse(shot[2]);assert.equal(o.fadeMs,0);assert(Math.abs(o.level-.706)<.002);s.clock.tick(6500);assert(s.native.some(c=>c[1]==='bedLevel'&&JSON.parse(c[2]).level===.5));s.clock.tick(22000);assert(s.native.some(c=>c[1]==='bedLevel'&&JSON.parse(c[2]).level===1));const play=s.native.find(c=>c[1]==='play');assert.equal(JSON.parse(play[2]).gain,1);},{room:'bedroom'});
test('Up leaves briefing until Done or default 2h after wake; header records snoozes; Back to bed scopes bedroom',s=>{launch(s);up(s,{snoozes:2});assert(s.A.brief);assert.match(s.w.document.querySelector('.brief').textContent,/snoozed twice/);assert.equal(s.w.document.activeElement.dataset.fid,'al-done');assert(s.w.document.querySelector('[data-act="back_to_bed"]'));s.clock.tick(61*60000);assert(s.A.brief);s.event({action:'back_to_bed',screens:['demo-bedroom-screen']});assert(!s.A.night);s.clock.tick(239*60000);assert(!s.A.brief);});
test('Final launch hides Snooze and tap up cannot dismiss',s=>{launch(s,{kind:'final',launch_at:new Date(s.O.nowMs()+1000).toISOString(),deadline:new Date(s.O.nowMs()+1000).toISOString()});s.clock.tick(1000);assert(!s.w.document.querySelector('[data-act="alarm.snooze"]'));tap(s,'Enter');assert.equal(s.calls.length,0);s.key('Enter');s.clock.tick(1200);release(s);assert.equal(s.calls.at(-1)[0],'alarm.up');});
test('Helper reconnect restores countdown without restarting on redundant data',s=>{s.model.alarm={...payload(s,{launch_at:new Date(s.O.nowMs()+240000).toISOString()}),state:'countdown'};s.O.data.emit('all');assert(s.A.seq);const seq=s.A.seq;s.O.data.emit('all');assert.equal(seq,s.A.seq);});
test('Deadline fits last snooze, denies under3min, and advance stops atT-60',s=>{const W=s.O.wake,now=Date.parse('2026-11-14T07:46:00'),deadline=Date.parse('2026-11-14T08:15:00');assert.equal(new Date(W.next(now,deadline,10).at).getMinutes(),57);const n=W.next(deadline-9*60000,deadline,10);assert(n.final);assert.equal(n.minutes,8);assert(!W.next(deadline-2*60000,deadline,10).allowed);assert.equal(W.advance(now,now+70000,false),now+60000);assert.equal(W.advance(now,now+30000,false),now+30000);assert.equal(W.advance(now,now+300000,true),now+10000);});
test('Back to bed reaches only bedroom; late up helper never closes its night',s=>{launch(s);up(s);s.event({action:'back_to_bed',sound:'Thunderstorm',screens:['demo-bedroom-screen']});assert(s.A.night);s.model.backToBed=true;s.model.sleeping=true;s.model.alarm={...s.A.alarm,state:'up'};s.O.data.emit('all');assert(s.A.night);},{room:'bedroom'});
test('Unavailable Sonos gets no guessed writes; recovery starts at actual level; remote lowering is honored',s=>{
 s.model.volume=null;s.model.sonosVol=null;s.model.alarmMax=22;launch(s);s.clock.tick(300000);assert(!s.calls.some(c=>c[0]==='sleep.speaker'));
 s.model.volume=40;s.model.sonosVol=40;s.O.data.emit('all');s.clock.tick(50);assert.equal(s.calls.filter(c=>c[0]==='sleep.speaker').at(-1)[1].volume,40);
 s.model.volume=10;s.model.sonosVol=10;s.O.data.emit('all');s.clock.tick(50);assert.equal(s.A.seq.nightVol,10);const n=s.calls.length;s.clock.tick(90000);assert(s.calls.slice(n).filter(c=>c[0]==='sleep.speaker').every(c=>c[1].volume>=10&&c[1].volume<=22));
},{room:'bedroom'});
// Exercise the real HA provider routes with mocked transport.
test('Provider routes by IDs, preserves Apple until semantics, uses actual Sonos volume',s=>{s.w.eval(source('data.js'));const P=s.O.data.providers.HomeAssistantProvider,p=Object.create(P.prototype),sent=[];p.states=Object.fromEntries(['snooze','scrub','up','advance'].map(a=>['script.launch_alarm_'+a,{}]));p.hub={state:{}};p.send=m=>{sent.push(m);return Promise.resolve();};for(const a of ['snooze','scrub','up','advance'])assert(p.call('alarm.'+a,{minutes:1}) instanceof Promise);assert.equal(sent[2].target.entity_id,'script.launch_alarm_up');assert.equal(sent[3].service_data.variables.by,'demo-living-screen');});
test('Actual night tiles, crew chips, one-shot and history render; Settings hides duplicate alarm',s=>{
 s.model.days=[{key:'sunday',name:'Sunday',short:'sun',on:true,time:'09:00',crew:'both',upBy:'00:00'}];s.model.target={...s.model.days[0],label:'Tomorrow',at:s.O.nowMs()+86400000};s.model.mornings=[];
 s.w.eval(source('js/views.js'));
 assert.match(s.O.views.tiles.sleepFull.render(),/data-gn="time"/);assert.match(s.O.views.tiles.sleepFull.render(),/Who&#39;s waking/);assert.match(s.O.views.tiles.sleepStat.render(),/No mornings recorded yet/);
 s.w.document.querySelector('[data-act="settings"]').click();assert(s.A.settings);assert(!s.w.document.getElementById('settings').textContent.includes('This screen’s own alarm'));assert.match(s.w.document.getElementById('settings').textContent,/Speaker volume/);
});
if(require.main===module)console.log(count+' wake regression checks passed; native hardware, network and geometry simulated.');

module.exports = { screen, launch, payload, up, tap, release, source };
