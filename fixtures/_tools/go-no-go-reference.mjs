// Non-normative reference for design/GO-NO-GO.md, used to check fixtures/go-no-go/cases.json.
import { readFileSync } from 'node:fs';
const fx = JSON.parse(readFileSync(process.argv[2], 'utf8'));
const ms = (s) => Date.parse(s);
const hhmm = (iso) => { const m = /T(\d\d):(\d\d)/.exec(iso); return [+m[1], +m[2]]; };
const fmt = (iso, tf) => { const [h, m] = hhmm(iso); if (tf === '24h') return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}`; return `${((h + 11) % 12) + 1}:${String(m).padStart(2, '0')} ${h < 12 ? 'AM' : 'PM'}`; };
function evaluate(c) {
  const now = ms(c.now), tf = c.time_format, min = 60000;
  const fresh = (x, limitMin) => x && x.as_of && now - ms(x.as_of) <= limitMin * min;
  const stale = [];
  if (!c.weather) stale.push('no weather'); else if (!fresh(c.weather, 90)) stale.push(`weather as of ${fmt(c.weather.as_of, tf)}`);
  if (!c.forecast) stale.push('no forecast'); else if (!fresh(c.forecast, 360)) stale.push(`forecast as of ${fmt(c.forecast.as_of, tf)}`);
  if (c.alerts?.source) { if (!c.alerts.as_of) stale.push('no weather alerts'); else if (!fresh(c.alerts, 30)) stale.push(`weather alerts as of ${fmt(c.alerts.as_of, tf)}`); }
  if (c.calendar?.required) { if (!c.calendar.as_of) stale.push('no calendar'); else if (!fresh(c.calendar, 30)) stale.push(`calendar as of ${fmt(c.calendar.as_of, tf)}`); }
  const blockers = [];
  if (c.disconnected_s >= 120) blockers.push('Home Assistant offline · retrying');
  for (const a of c.alerts?.items || []) if (['severe', 'extreme'].includes(a.severity) && ms(a.starts) < now + 3 * 60 * min && ms(a.ends) > now) blockers.push(`${a.event.toLowerCase()} until ${fmt(a.ends, tf)}`);
  if (c.house_check_on) for (const k of c.checks || []) if (k.status === 'problem' && k.morning) blockers.push(k.title);
  const wakeMs = ms(c.wake + ':00' + c.now.slice(-6));
  for (const e of c.calendar?.wake_rule_events || []) if (e.start.includes('T') && ms(e.start) < wakeMs && ms(e.end) > now) blockers.push(`${e.summary} started ${fmt(e.start, tf)}`);
  if (blockers.length) return { verdict: 'no_go', text: `No-Go: ${blockers[0]}` + (blockers.length > 1 ? ` · +${blockers.length - 1} more` : '') + (stale.length ? ' · checks incomplete' : '') };
  if (stale.length) return { verdict: 'incomplete', text: `Checks incomplete · ${stale[0]}` };
  const rows = c.forecast.hourly.filter((r) => ms(r.t) + 60 * min > now);
  const wet = (r) => r.precip_prob >= 40 || r.precip_mm >= 0.1;
  const band = (r) => { const q = (r.precip_mm || 0) / 4; return q > 4 ? 'heavy' : q >= 1 ? 'moderate' : 'light'; };
  const endOfDay = ms(c.now.slice(0, 10) + 'T23:59:00' + c.now.slice(-6));
  let w; const first = rows[0], next = rows.find(wet);
  if (first && ms(first.t) <= now && wet(first)) w = `Rain now, ${band(first)}`;
  else if (next && ms(next.t) - now <= 3 * 60 * min) w = `Rain from ${fmt(next.t, tf)}, ${band(next)}`;
  else if (next && ms(next.t) <= endOfDay) w = `Dry until ${fmt(next.t, tf)}`;
  else w = 'Dry all day';
  const ev = (c.calendar?.agenda_events || []).filter((e) => e.start.includes('T') && ms(e.start) >= now).sort((a, b) => ms(a.start) - ms(b.start))[0];
  return { verdict: 'go', text: `Go. ${w} · ${ev ? `first event ${fmt(ev.start, tf)}` : 'nothing on the calendar'}` };
}
let bad = 0;
for (const k of fx.cases) { const got = evaluate(k.input); if (got.verdict !== k.expect.verdict || got.text !== k.expect.text) { bad++; console.log(`MISMATCH ${k.id}\n  got ${JSON.stringify(got)}\n  exp ${JSON.stringify(k.expect)}`); } }
console.log(`${fx.cases.length - bad}/${fx.cases.length} cases match`); process.exit(bad ? 1 : 0);
