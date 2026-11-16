// Reference (non-normative) implementation of ROLES.md §6, used only to check FE-D5 expectations.
import { readFileSync } from 'node:fs';

export function suggest(ha) {
  const reg = Object.fromEntries(ha.entities.map((e) => [e.entity_id, e]));
  const devs = Object.fromEntries(ha.devices.map((d) => [d.id, d]));
  const areas = Object.fromEntries(ha.areas.map((a) => [a.area_id, a]));
  const st = Object.fromEntries(ha.states.map((s) => [s.entity_id, s]));
  const eligible = ha.states.filter((s) => { const r = reg[s.entity_id]; return !r || (!r.disabled_by && !r.hidden_by && !r.entity_category && r.platform !== 'flightday'); });
  const E = (domain) => eligible.filter((s) => s.entity_id.startsWith(domain + '.'));
  const devOf = (id) => devs[reg[id]?.device_id];
  const areaOf = (id) => reg[id]?.area_id ?? devOf(id)?.area_id ?? null;
  const name = (id) => (st[id]?.attributes.friendly_name || '').toLowerCase();
  const plat = (id) => reg[id]?.platform;
  const model = (id) => (devOf(id)?.model || '').toLowerCase();
  const feat = (id) => st[id]?.attributes.supported_features || 0;
  const unavail = (id) => (st[id]?.state === 'unavailable' ? -10 : 0);
  const sameDevice = (a, b) => reg[a]?.device_id && reg[a].device_id === reg[b]?.device_id;
  const byId = (a, b) => (a < b ? -1 : a > b ? 1 : 0);

  const KINDS = [['bathroom', /bath|toilet|\bwc\b|restroom|shower/], ['guest', /guest|spare/], ['kids', /kid|child|nursery|baby/],
    ['bedroom', /bed|master|primary|sleep/], ['kitchen', /kitchen/], ['dining', /dining/], ['living', /living|lounge|family room|\bden\b|sitting/],
    ['office', /office|study|desk|workroom/], ['hallway', /hall|entry|foyer|stair|landing|corridor/], ['garage', /garage/],
    ['outdoor', /porch|patio|yard|garden|deck|balcony|outdoor|outside|terrace|driveway|pool/]];
  const kind = (aid) => { const n = areas[aid].name.toLowerCase(); return (KINDS.find(([, re]) => re.test(n)) || ['other'])[0]; };
  const rooms = ha.areas.map((a) => ({ area: a.area_id, kind: kind(a.area_id) })).sort((a, b) => byId(a.area, b.area));

  function single(cands) {
    cands.sort((a, b) => b.score - a.score || byId(a.value, b.value));
    const [t, s] = cands;
    if (!t || t.score < 30) return { pick: null, confidence: 'none', ask: false };
    if (t.score >= 60 && (!s || t.score - s.score >= 20)) return { pick: t.value, confidence: 'high', ask: false };
    return { pick: t.value, confidence: 'low', ask: true };
  }
  const derived = (v) => (v == null ? { pick: null, confidence: 'none', ask: false } : { pick: v, confidence: 'high', ask: false });
  const roles = {};

  // bedroom
  const living = ha.areas.filter((a) => !['bathroom', 'hallway', 'garage', 'outdoor'].includes(kind(a.area_id)));
  const hasLM = (aid) => eligible.some((s) => /^(light|media_player)\./.test(s.entity_id) && areaOf(s.entity_id) === aid);
  roles.bedroom = single(ha.areas.filter((a) => kind(a.area_id) === 'bedroom' || (living.length === 1 && living[0].area_id === a.area_id)).map((a) => ({
    value: a.area_id,
    score: (kind(a.area_id) === 'bedroom' ? 60 : 0) + (/primary|master|main/.test(a.name.toLowerCase()) ? 10 : 0) + (hasLM(a.area_id) ? 10 : 0) + (living.length === 1 && living[0].area_id === a.area_id ? 40 : 0),
  })));
  const bed = roles.bedroom.pick;

  // sleep speaker
  const SPK = ['sonos', 'linkplay', 'squeezebox', 'music_assistant', 'heos', 'bluesound', 'yamaha_musiccast', 'bose'];
  const TVP = ['braviatv', 'webostv', 'samsungtv', 'androidtv', 'androidtv_remote', 'roku', 'vizio', 'philips_js'];
  roles.sleep_speaker = single(E('media_player').filter((s) => (feat(s.entity_id) & 4) && (feat(s.entity_id) & 512)).map((s) => {
    const id = s.entity_id, p = plat(id), m = model(id); let sc = 20;
    if (bed && areaOf(id) === bed) sc += 40;
    if (SPK.includes(p) || (p === 'cast' && /nest audio|nest mini|home mini|google home|nest hub|speaker/.test(m)) || (p === 'apple_tv' && /homepod/.test(m))) sc += 20;
    if (/bed/.test(name(id))) sc += 15;
    if (s.attributes.device_class === 'tv') sc -= 40;
    if (TVP.includes(p) || (p === 'apple_tv' && /apple tv/.test(m)) || (p === 'cast' && /chromecast|google tv/.test(m))) sc -= 30;
    if (['group', 'universal'].includes(p) || /group|everywhere|all speakers|whole house/.test(name(id))) sc -= 30;
    if (p === 'spotify') sc -= 20;
    return { value: id, score: sc + unavail(id) };
  }));
  roles.alarm_speaker = { pick: null, confidence: 'high', ask: false };
  roles.sleep_sound_on = { pick: roles.sleep_speaker.pick ? 'speaker' : 'screens', confidence: 'high', ask: false };

  // wake lights
  const wl = bed ? [...E('light').filter((s) => areaOf(s.entity_id) === bed).map((s) => ({ v: s.entity_id, sc: 60 })),
    ...E('switch').filter((s) => areaOf(s.entity_id) === bed && /\blamp\b|\blights?\b/.test(name(s.entity_id))).map((s) => ({ v: s.entity_id, sc: 50 }))] : [];
  const wlp = wl.filter((x) => x.sc >= 40).sort((a, b) => b.sc - a.sc || byId(a.v, b.v)).map((x) => x.v);
  const wlc = !wlp.length ? 'none' : roles.bedroom.confidence === 'high' ? 'high' : 'low';
  roles.wake_lights = { pick: wlp, confidence: wlc, ask: wlc === 'low' };
  roles.ring_lights = { pick: [], confidence: 'high', ask: false };
  roles.goodnight_off = { pick: { lights: 'all', switches: E('switch').filter((s) => /\b(lamp|lights?|string|led)\b/.test(name(s.entity_id))).map((s) => s.entity_id).sort(byId), media: 'all', except: [] }, confidence: 'high', ask: false };

  // thermostat
  roles.thermostat = single(E('climate').filter((s) => feat(s.entity_id) & 3).map((s) => {
    const id = s.entity_id, modes = s.attributes.hvac_modes || []; let sc = 30;
    if (modes.includes('heat')) sc += 20; if (modes.includes('cool')) sc += 20;
    const a = areaOf(id); if (a && ['hallway', 'living'].includes(kind(a))) sc += 10;
    if (/portable|space heater|\btrv\b|radiator|valve|window|pool|spa|water heater/.test(name(id))) sc -= 40;
    return { value: id, score: sc + unavail(id) };
  }));
  const th = roles.thermostat.pick;
  roles.thermostat_sensor = derived(th ? (E('sensor').filter((s) => s.attributes.device_class === 'temperature' && sameDevice(s.entity_id, th)).map((s) => s.entity_id).sort(byId)[0] ?? null) : null);

  // indoor temperature
  const climateDevices = new Set(E('climate').map((s) => reg[s.entity_id]?.device_id).filter(Boolean));
  const it = E('sensor').filter((s) => {
    const id = s.entity_id, a = areaOf(id);
    return s.attributes.device_class === 'temperature' && a && kind(a) !== 'outdoor' && !climateDevices.has(reg[id]?.device_id)
      && !/cpu|processor|battery|outdoor|outside|soil|water|pool|fridge|freezer|oven|probe|dew/.test(name(id));
  }).map((s) => s.entity_id).sort(byId).map((id) => {
    const hums = E('sensor').filter((h) => h.attributes.device_class === 'humidity');
    const hum = hums.find((h) => sameDevice(h.entity_id, id))?.entity_id
      ?? hums.find((h) => areaOf(h.entity_id) === areaOf(id) && h.entity_id === id.replace('temperature', 'humidity'))?.entity_id ?? null;
    return { temperature: id, humidity: hum, area: areaOf(id), weight: 1 };
  });
  roles.indoor_temperature = it.length ? { pick: it, confidence: 'low', ask: true } : { pick: [], confidence: 'none', ask: false };

  // weather
  const WORDER = ['weatherkit', 'accuweather', 'pirateweather', 'openweathermap', 'tomorrowio', 'met', 'nws', 'metoffice'];
  const wrank = (p) => (WORDER.includes(p) ? WORDER.indexOf(p) : 100);
  const w = E('weather').map((s) => { const id = s.entity_id; const sc = 40 + (feat(id) & 2 ? 20 : 0) + (feat(id) & 1 ? 10 : 0) + (s.state === 'unavailable' ? -30 : 0); return { id, sc }; })
    .filter((x) => x.sc >= 40).sort((a, b) => b.sc - a.sc || wrank(plat(a.id)) - wrank(plat(b.id)) || byId(plat(a.id) || '', plat(b.id) || '') || byId(a.id, b.id)).map((x) => x.id);
  roles.weather = { pick: [...w, 'open_meteo'], confidence: 'high', ask: false };
  let fl = null;
  for (const wid of w) { const f = E('sensor').filter((s) => sameDevice(s.entity_id, wid) && /realfeel|feels like|apparent/.test(name(s.entity_id))).map((s) => s.entity_id).sort(byId)[0]; if (f) { fl = f; break; } }
  roles.weather_feels_like = derived(fl);

  // people (needed for wake_rule_calendars)
  const ppl = E('person').map((s) => s.entity_id).sort(byId);
  const used = {};
  const people = ppl.map((pid) => {
    const fn = (st[pid].attributes.friendly_name || '').split(/\s+/)[0].toLowerCase().replace(/[^a-z0-9]/g, '_');
    used[fn] = (used[fn] || 0) + 1; const id = used[fn] > 1 ? `${fn}_${used[fn]}` : fn;
    let notify = null;
    for (const t of st[pid].attributes.device_trackers || []) {
      const d = devOf(t); if (plat(t) === 'mobile_app' && d) {
        const want = d.name.toLowerCase().replace(/[^a-z0-9]/g, '');
        const svc = (ha.services.notify || []).filter((n) => n.startsWith('mobile_app_')).sort().find((n) => n.slice(11).replace(/_/g, '') === want);
        if (svc) { notify = 'notify.' + svc; break; }
      }
    }
    return { id, person: pid, wakes: !!st[pid].attributes.user_id, notify, first: (st[pid].attributes.friendly_name || '').split(/\s+/)[0].toLowerCase() };
  });

  // calendars and due
  const DUE = /due|assign|homework|course|canvas|instructure/;
  const dueCal = E('calendar').filter((s) => DUE.test(name(s.entity_id))).map((s) => s.entity_id);
  const dueTodo = E('todo').filter((s) => feat(s.entity_id) & (16 | 32)).map((s) => s.entity_id);
  const due = [...dueCal, ...dueTodo].sort(byId);
  roles.due = due.length ? { pick: due, confidence: 'low', ask: true } : { pick: [], confidence: 'none', ask: false };
  const agenda = E('calendar').filter((s) => !dueCal.includes(s.entity_id) && plat(s.entity_id) !== 'holiday' && !/holiday|birthday|moon|sports|fixtures|weather|tv/.test(name(s.entity_id))).map((s) => s.entity_id).sort(byId);
  roles.agenda_calendars = agenda.length ? { pick: agenda, confidence: 'high', ask: false } : { pick: [], confidence: 'none', ask: false };
  const firsts = people.filter((p) => p.wakes).map((p) => p.first);
  const wr = agenda.filter((c) => firsts.some((f) => f && name(c).includes(f)) || /family|home|shared|household/.test(name(c)));
  roles.wake_rule_calendars = wr.length ? { pick: wr, confidence: 'high', ask: false } : { pick: [], confidence: 'none', ask: false };
  roles.wake_rule_due = { pick: dueCal.length > 0, confidence: 'high', ask: false };

  // vacuum
  roles.vacuum = single(E('vacuum').map((s) => ({ value: s.entity_id, score: 60 + unavail(s.entity_id) })));
  const vac = roles.vacuum.pick;
  roles.vacuum_map = derived(vac ? (E('image').filter((s) => sameDevice(s.entity_id, vac) && /map/.test(name(s.entity_id))).map((s) => s.entity_id).sort(byId)[0] ?? null) : null);

  // cameras
  const slot = (n) => (/front|door|porch|entry|doorbell/.test(n) ? 'front' : /drive|garage|car/.test(n) ? 'drive' : /back|yard|garden|patio|side/.test(n) ? 'yard' : /living|kitchen|nursery|baby|indoor|room|hall|office|bedroom|den/.test(n) ? 'indoor' : 'other');
  const cams = E('camera').map((s) => s.entity_id).sort(byId).map((id) => {
    const allOnDev = ha.states.filter((x) => sameDevice(x.entity_id, id));
    return {
      entity: id, slot: slot(name(id)),
      last_event: E('image').filter((x) => sameDevice(x.entity_id, id) && /event|snapshot/.test(name(x.entity_id))).map((x) => x.entity_id).sort(byId)[0] ?? null,
      battery: allOnDev.some((x) => x.attributes.device_class === 'battery') || ['eufy_security', 'ring', 'blink', 'aarlo'].includes(plat(id)),
    };
  });
  roles.cameras = cams.length ? { pick: cams, confidence: 'low', ask: true } : { pick: [], confidence: 'none', ask: false };
  roles.doorbell = single([
    ...E('event').filter((s) => s.attributes.device_class === 'doorbell').map((s) => ({ value: s.entity_id, score: 70 })),
    ...E('binary_sensor').filter((s) => /ding|doorbell/.test(name(s.entity_id))).map((s) => ({ value: s.entity_id, score: 50 })),
    ...E('camera').filter((s) => /doorbell/.test(name(s.entity_id))).map((s) => ({ value: s.entity_id, score: 40 })),
  ]);
  roles.security = single(E('alarm_control_panel').map((s) => ({ value: s.entity_id, score: 60 + unavail(s.entity_id) })));

  // tvs
  const TVPLAT = ['braviatv', 'webostv', 'samsungtv', 'androidtv_remote', 'androidtv', 'vizio', 'philips_js'];
  const IPC = ['braviatv', 'webostv', 'samsungtv', 'vizio', 'philips_js'];
  const tvc = E('media_player').filter((s) => s.attributes.device_class === 'tv' || TVPLAT.includes(plat(s.entity_id))).map((s) => s.entity_id).sort(byId);
  const isStreamer = (id) => (plat(id) === 'apple_tv' && /apple tv/.test(model(id))) || (['cast', 'androidtv'].includes(plat(id)) && /chromecast|google tv|shield|fire tv/.test(model(id)));
  const tvs = [];
  const areaGroups = {};
  for (const id of tvc) { const a = areaOf(id); if (a) (areaGroups[a] ||= []).push(id); else tvs.push({ media_player: id, area: null }); }
  const withArea = Object.keys(areaGroups).sort(byId).map((a) => {
    const g = areaGroups[a].sort((x, y) => (IPC.includes(plat(y)) - IPC.includes(plat(x))) || byId(x, y));
    return { media_player: g[0], area: a };
  });
  const allTvs = [...withArea, ...tvs.sort((x, y) => byId(x.media_player, y.media_player))].map((t) => {
    const id = t.media_player;
    const remotes = E('remote').map((s) => s.entity_id).sort(byId);
    const remote = remotes.find((r) => sameDevice(r, id)) ?? (t.area ? remotes.find((r) => areaOf(r) === t.area) : null) ?? null;
    const streams = E('media_player').map((s) => s.entity_id).filter((m) => m !== id && isStreamer(m)).sort(byId);
    const streamer = streams.find((m) => sameDevice(m, id)) ?? (t.area ? streams.find((m) => areaOf(m) === t.area) : null) ?? null;
    const extras = [];
    if (plat(id) === 'braviatv') extras.push('bravia_picture_off');
    if ((remote && plat(remote) === 'androidtv_remote') || plat(id) === 'androidtv_remote') extras.push('bring_to_front');
    return { media_player: id, remote, streamer, area: t.area, extras };
  });
  roles.tvs = !allTvs.length ? { pick: [], confidence: 'none', ask: false } : { pick: allTvs, confidence: allTvs.every((t) => t.area) ? 'high' : 'low', ask: !allTvs.every((t) => t.area) };
  roles.ai = E('ai_task').length ? { pick: null, confidence: 'low', ask: true } : { pick: null, confidence: 'none', ask: false };
  roles.hidden = { pick: [], confidence: 'high', ask: false };

  const modules = { launch_alarm: true, goodnight: true, comfort_schedule: false, smart_comfort: false, space: true, cameras: cams.length > 0, vacuum: !!vac, countdowns: true, builder_desk: false, ai_brief: false, flight_plan: false, weather: true, room_sensors: it.length > 0, house_check: false, morrowdock: false };
  const TF12 = ['US', 'CA', 'AU', 'NZ', 'PH', 'IN', 'PK', 'EG', 'SA'];
  return {
    home: { name: ha.config.location_name, zone: 'zone.home' }, rooms,
    people: { ask: people.length >= 2, list: people.map(({ first, ...p }) => p) },
    roles, modules,
    defaults: { time_format: TF12.includes(ha.config.country) ? '12h' : '24h', units: ha.config.unit_system === 'us_customary' ? 'imperial' : 'metric' },
  };
}

// compare
let failed = 0;
for (const f of process.argv.slice(2)) {
  const fx = JSON.parse(readFileSync(f, 'utf8'));
  const got = suggest(fx.ha), exp = fx.expected;
  const diffs = [];
  for (const k of ['home', 'rooms', 'people', 'modules', 'defaults']) if (JSON.stringify(got[k]) !== JSON.stringify(exp[k])) diffs.push(`${k}\n    got ${JSON.stringify(got[k])}\n    exp ${JSON.stringify(exp[k])}`);
  for (const r of Object.keys(exp.roles)) if (JSON.stringify(got.roles[r]) !== JSON.stringify(exp.roles[r])) diffs.push(`roles.${r}\n    got ${JSON.stringify(got.roles[r])}\n    exp ${JSON.stringify(exp.roles[r])}`);
  for (const r of Object.keys(got.roles)) if (!(r in exp.roles)) diffs.push(`roles.${r} missing from expected`);
  // accepted_config consistency
  for (const [r, v] of Object.entries(exp.roles)) if (JSON.stringify(fx.accepted_config.roles[r]) !== JSON.stringify(v.pick)) diffs.push(`accepted_config.roles.${r} != expected pick`);
  console.log(`${fx.id}: ${diffs.length ? 'MISMATCH' : 'match'} (${Object.keys(exp.roles).length} roles)`);
  diffs.forEach((d) => console.log('  ' + d));
  failed += diffs.length;
}
process.exit(failed ? 1 : 0);
