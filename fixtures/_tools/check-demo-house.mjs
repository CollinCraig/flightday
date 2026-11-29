// Resolves demo-house relative-time tokens (DEMO-HOUSE.md §3) and checks references. Scratch tool only.
import { readFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
const dir = process.argv[2], schema = process.argv[3], validator = process.argv[4];
const J = (f) => JSON.parse(readFileSync(`${dir}/${f}`, 'utf8'));
const files = ['manifest.json', 'ha.json', 'model.json', 'calendars.json', 'todo.json', 'scenarios.json', 'hub.json', 'simulation.json'];
const TOKEN = /^@(?:(local):)?(now|today|tomorrow|day[+-]\d+|hour[+-]\d+|lastwake)((?:[+-]\d+[dhms])*)(?: (\d\d):(\d\d))?$/;
const SPECIAL = /^@(derived|scenario\.[a-z.]+)$/;
const now = new Date('2026-11-16T08:12:00-05:00');   // a fixed demo clock for the check
let bad = [], count = 0;
function resolve(v) {
  if (typeof v !== 'string' || !v.startsWith('@')) return v;
  count++;
  if (SPECIAL.test(v)) return v;
  const m = TOKEN.exec(v); if (!m) { bad.push(v); return v; }
  const [, local, anchor, offs, hh, mm] = m;
  let d = new Date(now);
  if (anchor === 'today' || anchor === 'tomorrow' || anchor.startsWith('day')) {
    const n = anchor === 'today' ? 0 : anchor === 'tomorrow' ? 1 : parseInt(anchor.slice(3), 10);
    d = new Date(now); d.setDate(d.getDate() + n); if (!hh) return d.toISOString().slice(0, 10);
  }
  if (anchor.startsWith('hour')) { d.setMinutes(0, 0, 0); d.setHours(d.getHours() + parseInt(anchor.slice(4), 10)); }
  if (anchor === 'lastwake') { d.setHours(6, 45, 0, 0); if (d > now) d.setDate(d.getDate() - 1); }
  if (hh) d.setHours(+hh, +mm, 0, 0);
  for (const [, sign, n, u] of offs.matchAll(/([+-])(\d+)([dhms])/g)) d = new Date(+d + (sign === '-' ? -1 : 1) * n * { d: 864e5, h: 36e5, m: 6e4, s: 1e3 }[u]);
  return local ? d.toISOString().slice(0, 16) : d.toISOString();
}
const walk = (o) => Array.isArray(o) ? o.map(walk) : o && typeof o === 'object' ? Object.fromEntries(Object.entries(o).map(([k, v]) => [k, walk(v)])) : resolve(o);
const data = Object.fromEntries(files.map((f) => [f, walk(J(f))]));
console.log(`tokens: ${count}, unparseable: ${bad.length}`, bad.slice(0, 5));
// references
const ids = new Set(data['ha.json'].states.map((s) => s.entity_id));
const cfg = data['model.json'].config;
const refs = [];
const collect = (o) => { if (typeof o === 'string' && /^[a-z_]+\.[a-z0-9_]+$/.test(o) && !o.startsWith('notify.')) refs.push(o); else if (o && typeof o === 'object') Object.values(o).forEach(collect); };
collect(cfg.roles); cfg.people.forEach((p) => refs.push(p.person)); collect(data['model.json'].entities); collect(data['model.json'].lists);
collect(Object.keys(data['calendars.json'])); collect(Object.keys(data['todo.json']));
for (const sc of Object.values(data['scenarios.json'])) if (sc.states) refs.push(...Object.keys(sc.states));
const missing = [...new Set(refs)].filter((r) => !ids.has(r) && r !== 'open_meteo');
console.log(`entity references: ${new Set(refs).size}, missing: ${missing.length}`, missing);
const regIds = new Set(data['ha.json'].entities.map((e) => e.entity_id)), devIds = new Set(data['ha.json'].devices.map((d) => d.id));
const unknownDevices = data['ha.json'].entities.filter(e => e.device_id && !devIds.has(e.device_id));
const unknownStates = [...ids].filter(id => !regIds.has(id));
const scenarios = data['scenarios.json'];
const badWeather = Object.values(scenarios).filter(s => typeof s.weather === 'string' && !scenarios[s.weather]);
const screensOK = Object.values(data['manifest.json'].this_screen).every(id => cfg.screens.some(screen => screen.id === id));
console.log('Unknown devices:', unknownDevices.length, 'unknown states:', unknownStates.length,
            'unresolved weather scenarios:', badWeather.length, 'screen IDs valid:', screensOK);
if (bad.length || missing.length || unknownDevices.length || unknownStates.length || badWeather.length || !screensOK) {
  process.exitCode = 1;
}
execFileSync(process.execPath, [validator, schema, '-'], { input: JSON.stringify(cfg), stdio: ['pipe', 'inherit', 'inherit'] });
