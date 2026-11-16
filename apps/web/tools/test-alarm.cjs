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
function screen({ mode = 'tv', audio = 'auto', room = 'living room', behavior = 'off', retained, now = Date.parse('2026-11-14T12:00:00Z') } = {}) {
  const dom = new JSDOM(source('index.html').replace(/<script[^>]*src=[^>]*><\/script>/g, ''), { url: 'https://wall.test/?mode=' + mode, runScripts: 'outside-only', pretendToBeVisual: true });
  const w = dom.window;
  // Deterministic layout for the spatial focus engine; jsdom has no renderer.
  w.HTMLElement.prototype.getClientRects = function () { return this.closest('[hidden]') ? [] : [this.getBoundingClientRect()]; };
  w.HTMLElement.prototype.getBoundingClientRect = function () { const n = this.dataset.fid === 'al-scrub' ? 1 : this.dataset.fid === 'al-ok' ? 2 : 0; return { left: n * 120, right: n * 120 + 100, top: 0, bottom: 40, width: 100, height: 40 }; };
  const clock = FakeTimers.withGlobal(w).install({ now, toFake: ['Date', 'setTimeout', 'clearTimeout', 'setInterval', 'clearInterval', 'requestAnimationFrame', 'cancelAnimationFrame'] });
  w.eval(source('js/config.js'));
  const O = w.OW, calls = [], native = [], nativeSubs = [];
  O.config.set('room', room); O.config.set('sleep.audio', audio); O.config.set('sleep.behavior', behavior);
  if (retained) O.store.set('alarmControl', retained);
  O.icon = () => '<svg></svg>';
  O.net = { native: false };
  O.host = { available: false, log() {}, setBrightness(n) { native.push(['brightness', n]); }, setSchedule() {}, exit() {} };
  w.OmarchyNative = new Proxy({}, { get: (_, fn) => (...args) => { native.push([fn, ...args]); return ['tvInputs', 'tvApps'].includes(fn) ? '[]' : null; } });
  O.onNative = (fn) => nativeSubs.push(fn);
  const model = { days: [{}], master: true, sleeping: false, time: '07:45', enabled: true, volume: 12, alarmMax: 20, sound: 'Thunderstorm', target: { at: now + 600000, on: true } };
  O.data = O.emitter({ state: { launch: model, lights: [], events: [], demo: {}, cameras: [] }, status: { provider: 'ha' }, start() {}, has() { return false; }, isDemo() { return false; }, position() { return 0; }, agenda() { return { today: [], tomorrow: [], later: [], next: null }; }, call(action, p) { calls.push([action, p]); return Promise.resolve(); } });
  O.usage = O.emitter({ data: null, start() {} });
  O.space = O.emitter({ launches: [], news: [], events: [], crew: { count: 0 }, live: null, start() {}, watchIss() {}, lookUp() { return null; } });
  O.bg = O.emitter({ current: null, start() {}, reschedule() {}, reason: '' });
  O.globe = O.emitter({ hide() {} });
  O.views = { tiles: { spotlight: { index: 0 } }, dueList: () => [], sleepModel: () => model, sleep: {}, build() {}, update() {}, renderTile() {}, refreshStale() {}, alerts: () => [], heroLaunch: () => null };
  w.eval(source('js/focus.js'));
  // App boot exactly once, synchronously, with the DOM already present.
  Object.defineProperty(w.document, 'readyState', { value: 'complete' });
  w.eval(source('js/app.js'));
  const event = (d) => O.data.emit('wall-event', d);
  const key = (name) => w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: name, bubbles: true, cancelable: true }));
  return { w, O, A: O.app, clock, calls, native, model, event, key, nativeEvent(name, p) { nativeSubs.forEach((f) => f(name, p)); }, stop() { clock.uninstall(); w.close(); } };
}
function test(name, fn) { const s = screen(); try { fn(s); console.log('PASS', name); count++; } finally { s.stop(); } }
function launch(s, seconds = 600) { s.event({ action: 'launch_sequence', launch_at: new Date(s.O.nowMs() + seconds * 1000).toISOString() }); assert(s.A.seq, 'HA event payload reaches onWallEvent'); }
function noSound(s) { assert(!s.native.some((c) => c[0] === 'nightAudio' && ['play', 'shot'].includes(c[1])), 'no sound requested'); }
test('HA payload, remote arrows, OK default Snooze, Back scrub', (s) => {
  launch(s); assert.equal(s.w.document.activeElement.dataset.fid, 'al-snooze');
  s.key('ArrowRight'); assert(s.A.seq); assert.equal(s.w.document.activeElement.dataset.fid, 'al-scrub');
  s.key('ArrowLeft'); s.key('Enter'); assert.equal(s.calls.filter((c) => c[0] === 'alarm.snooze').length, 1);
  assert.equal(s.A.seq, null); assert(s.A.snoozedUntil); assert.match(s.w.document.getElementById('liftoff').textContent, /Snoozed · launch at/);
  s.nativeEvent('back'); assert.equal(s.calls.at(-1)[0], 'alarm.scrub'); assert.equal(s.A.snoozedUntil, 0); assert.equal(s.A.ws, 'home');
  noSound(s);
});
test('Snooze stays quiet 9 min, then exactly 60 seconds; duplicate HA count is harmless', (s) => {
  launch(s); s.key('Enter'); const until = s.A.snoozedUntil;
  s.event({ action: 'wake' }); assert.equal(s.A.seq, null); assert(!s.A.brief);
  s.clock.tick(539999); assert.equal(s.A.seq, null);
  s.clock.tick(1); assert.equal(s.A.seq.t0, until); assert.equal(s.A.seq.dur, 60000); assert(!s.A.seq.go);
  const seq = s.A.seq; s.event({ action: 'launch_sequence', launch_at: new Date(until).toISOString(), countdown_seconds: 60 }); assert.equal(s.A.seq, seq);
  s.clock.tick(59999); assert(!s.A.seq.go); s.clock.tick(1); assert(s.A.seq.go); noSound(s);
});
test('Snoozing again restarts deadline and Scrub cancels the pending retry', (s) => {
  launch(s); s.key('Enter'); const first = s.A.snoozedUntil;
  s.clock.tick(120000); s.key('Enter'); assert.equal(s.A.snoozedUntil, first + 120000);
  s.clock.tick(420000); assert.equal(s.A.seq, null);
  s.event({ action: 'scrub' }); s.clock.tick(12 * 60000); assert.equal(s.A.seq, null); assert(!s.A.brief); assert.equal(s.A.snoozedUntil, 0);
  s.event({ action: 'wake' }); s.nativeEvent('launch'); assert(!s.A.brief); noSound(s);
});
test('Scrub received on another area stops night audio, retries and returns Home', (s) => {
  s.A.setWorkspace('status'); s.A.enterNight({}); s.event({ action: 'scrub' });
  assert(!s.A.night); assert.equal(s.A.ws, 'home'); assert(s.w.document.getElementById('liftoff').hidden);
  assert(s.native.some((c) => c[0] === 'nightAudio' && c[1] === 'stop' && JSON.parse(c[2]).fadeMs === 0));
  s.model.sleeping = true; s.O.data.emit('all'); s.nativeEvent('lux', 0); s.clock.tick(31000); s.nativeEvent('lux', 0); assert(!s.A.night); assert(!s.A.seq);
});
test('Scrub during liftoff cancels the pending briefing and every audio voice', (s) => {
  launch(s, 1); s.clock.tick(1000); assert(s.A.seq.go);
  s.event({ action: 'scrub' }); s.clock.tick(10000); assert(!s.A.brief); assert.equal(s.A.seq, null);
  assert(s.w.document.getElementById('liftoff').hidden);
});
test('Alarm briefing defaults to Snooze and its touch button uses HA', (s) => {
  launch(s, 1); s.clock.tick(10000); assert(s.A.brief); assert.equal(s.w.document.activeElement.dataset.fid, 'al-snooze');
  s.w.document.querySelector('[data-act="brief.snooze"]').click(); assert(s.A.snoozedUntil); assert(!s.A.brief);
  assert.equal(s.calls.at(-1)[0], 'alarm.snooze');
});
test('Keyboard Back scrubs the house during count', (s) => { launch(s); s.key('Escape'); assert.equal(s.calls.at(-1)[0], 'alarm.scrub'); assert.equal(s.A.seq, null); });
test('Snooze recovers from HA script timestamps after a missed event', (s) => {
  s.model.alarmControl = { action: 'snooze', at: s.O.nowMs(), until: s.O.nowMs() + 600000 };
  s.O.data.emit('all'); assert(s.A.snoozedUntil); s.clock.tick(540000); assert.equal(s.A.seq.dur, 60000);
});
{
  const s = screen({ mode: 'panel', audio: 'off' }); try { launch(s); s.key('Enter'); s.clock.tick(600000); noSound(s); assert(!s.calls.some((c) => c[0] === 'sleep.speaker')); console.log('PASS panel is silent and never owns Sonos'); count++; } finally { s.stop(); }
}
{
  const s = screen({ room: 'bedroom' }); try {
    launch(s); assert(s.native.some((c) => c[0] === 'nightAudio' && c[1] === 'play'));
    s.clock.tick(599000); assert(s.calls.some((c) => c[0] === 'sleep.speaker' && c[1].volume > 12));
    assert(s.calls.filter((c) => c[0] === 'sleep.speaker').every((c) => c[1].volume <= 20));
    s.key('Enter'); assert.equal(s.calls.filter((c) => c[0] === 'sleep.speaker').at(-1)[1].volume, 12);
    const n = s.native.length; s.clock.tick(539999); assert(!s.native.slice(n).some((c) => c[0] === 'nightAudio' && c[1] === 'play'));
    console.log('PASS bedroom audio ownership, capped ramp and restore'); count++;
  } finally { s.stop(); }
}
{
  const now = Date.parse('2026-11-14T12:00:00Z'), retained = { action: 'snooze', at: now - 240000, until: now + 360000, suppressUntil: now + 2700000 };
  const s = screen({ now, retained }); try { assert.equal(s.A.snoozedUntil, retained.until); s.clock.tick(300000); assert.equal(s.A.seq.dur, 60000); console.log('PASS restart retains absolute snooze deadline'); count++; } finally { s.stop(); }
}
{
  const s = screen({ behavior: 'stay_on' }); try { launch(s); s.key('Enter'); assert(s.A.snoozedUntil); assert(s.w.document.getElementById('liftoff').hidden); assert(!s.w.document.getElementById('alarmbar').hidden); console.log('PASS stay-on preference preserves dashboard'); count++; } finally { s.stop(); }
}
// Real provider routing: no missing hold script, no optimistic success when a script is absent.
{
  const s = screen(); try {
    s.w.eval(source('data.js'));
    const P = s.O.data.providers.HomeAssistantProvider, provider = Object.create(P.prototype), sent = [];
    provider.states = { 'script.launch_alarm_snooze': {}, 'script.launch_alarm_scrub': {} };
    provider.hub = { state: {} }; provider.send = (m) => { sent.push(m); return Promise.resolve(); };
    for (const action of ['alarm.snooze', 'alarm.hold', 'alarm.scrub']) assert(provider.call(action) instanceof Promise);
    assert.deepEqual(sent.map((m) => m.target.entity_id), ['script.launch_alarm_snooze', 'script.launch_alarm_snooze', 'script.launch_alarm_scrub']);
    delete provider.states['script.launch_alarm_scrub']; assert.equal(provider.call('alarm.scrub'), false);
    s.O.data.provider = provider; assert(s.O.data.call('alarm.snooze') instanceof Promise);
    console.log('PASS HA service mapping, hold alias and result propagation'); count++;
  } finally { s.stop(); }
}
console.log(`${count} alarm regression checks passed; no hardware or network used.`);
