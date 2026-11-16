/* WEB-AG. LAN prefs client. Pair words live only in memory and the approval card.
 * No telemetry, persistence, automatic decisions, media, wake or native calls. */
(function () {
  'use strict';
  const O = window.OW, esc = O.esc;
  const scopes = {
    'flightday:actions:request': 'Ask for house actions (house rules still decide)',
    'flightday:results:read': 'Read its own results',
    'flightday:state:read': 'Read house status (no cameras, security or people)'
  };
  const canonicalFingerprint = value => typeof value === 'string' && /^[a-z]+(?:-[a-z]+)*(?:·[a-z]+(?:-[a-z]+)*){3}$/.test(value);
  const S = { available: false, agents: [], pending: [], activity: [], lines: [], pairs: [], status: '', windowUntil: null, message: '', pairMessage: '', selected: false, busy: false };
  let messageUntil = 0, pairAgent = '', epoch = 0, refreshing = false, rerun = false, socket, retry, started = false, transport = request;
  const statusLabel = value => ({on:'On',off:'Off',needs_setup:'Needs setup',error:'Error'}[value] || 'Unavailable');
  const names = new Map(), dismissed = new Map(), consumed = new Set();
  const now = () => O.nowMs();
  const future = t => Number.isFinite(Date.parse(t)) && Date.parse(t) > now();
  const screen = () => O.model?.screen();
  const bedroom = () => !!(O.model?.isBedroom?.() || /bedroom/i.test(String(O.config.get('room') || '')));
  const tv = () => !!(O.isTV || screen()?.kind === 'tv' || O.mode === 'tv');
  function quiet() {
    const launch = O.data?.state?.launch, hour = O.now().getHours();
    const wake = O.views?.sleepModel?.()?.target?.at;
    return !!(O.app?.night || O.app?.shutdown || O.app?.ws === 'night' || O.isDream || launch?.sleeping || O.data?.provider?.states?.['input_boolean.sleep_mode']?.state === 'on' || hour >= 22 || (launch?.state !== 'up' && hour < 12 && (!Number.isFinite(wake) || now() < wake + 1800000)));
  }
  function admin() {
    const c = O.data?.client;
    if (c?.contract === 3 || O.data?.contract === 3) return c?.ready && !c.readOnly && c.info?.principal === 'admin';
    return !!O.config.get('wallhub.token') && !tv() && ['panel', 'desktop', 'web'].includes(O.mode);
  }
  const identity = () => O.mode === 'panel' ? 'panel' : 'mac'; // hub's implemented legacy human labels
  function permitted(kind) {
    if (!S.available || tv() || bedroom() || O.isDream) return false;
    if (kind === 'confirm') {
      const s = screen();
      const allowed = admin() || s && (s.alarm || ['house', 'admin'].includes(s.control));
      return !!allowed && (!quiet() || O.mode === 'panel') && O.app?.ws !== 'night';
    }
    return admin() && !quiet() && O.app?.ws !== 'night';
  }
  function lanBase() {
    try {
      const u = new URL(O.hub?.base?.() || '');
      const h = u.hostname;
      const local = h === 'localhost' || h === '[::1]' || h.endsWith('.local') || h.endsWith('.lan') || /^127\./.test(h) || /^10\./.test(h) || /^192\.168\./.test(h) || /^172\.(1[6-9]|2\d|3[01])\./.test(h);
      return local && ['http:', 'https:'].includes(u.protocol) && !u.username && !u.password ? u.origin : null;
    } catch (_) { return null; }
  }
  async function request(path, method = 'GET', body) {
    const base = lanBase(), token = O.config.get('wallhub.token');
    if (!base || !token || tv() || bedroom() || O.demo?.active || O.data?.client?.info?.principal === 'screen') return { ok: false, status: 0 };
    const ctl = new AbortController(), timer = setTimeout(() => ctl.abort(), 7000);
    try {
      const r = await fetch(base + '/v1/agent/' + path, { method, redirect: 'error', cache: 'no-store', signal: ctl.signal, headers: { Authorization: 'Bearer ' + token, ...(body ? { 'Content-Type': 'application/json' } : {}) }, ...(body ? { body: JSON.stringify(body) } : {}) });
      let data; try { data = await r.json(); } catch (_) { data = null; }
      return { ok: r.ok, status: r.status, data, retryAfter: r.headers.get('Retry-After') };
    } catch (_) { return { ok: false, status: 0 }; } finally { clearTimeout(timer); }
  }
  function errorCopy(r, pairing = false) {
    const code = r?.data?.error?.code;
    if (r?.status === 429) {
      const seconds = Number(r.retryAfter), date = Number.isFinite(seconds) ? now() + seconds * 1000 : Date.parse(r.retryAfter);
      return (pairing ? 'Too many sign-in attempts. Try again' : 'Too many requests. Try again') + (Number.isFinite(date) ? ' after ' + time(date) : ' later') + '.';
    }
    const errors = {
      request_replaced: 'That request was replaced. Nothing was paired. Compare the new words before approving.',
      fingerprint_mismatch: "Those words didn't match. Nothing was paired. Start again on Dot's side.",
      ambiguous: "More than one sign-in is waiting. Pick the one whose words match Dot's page.",
      state_changed: 'The house changed since the agent asked · nothing changed',
      confirm_expired: pairing ? "That sign-in expired. Nothing was paired. Start again on Dot's side, then tap Pair an agent." : 'Expired · nothing changed',
      expired: "That sign-in expired. Nothing was paired. Start again on Dot's side, then tap Pair an agent.",
      not_found: pairing ? 'That sign-in is no longer waiting. Nothing was paired.' : 'That request is no longer waiting · nothing changed',
      unauthorized: 'Agent controls are unavailable on this screen.'
    };
    return errors[code] || 'Could not confirm the change. Check the connection and try again.';
  }
  const time = t => new Date(t).toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit', hour12: true });
  const day = t => new Date(t).toLocaleDateString('en-US', { weekday: 'short', month: 'short', day: 'numeric' });
  const left = t => { const n = Math.max(0, Math.ceil((Date.parse(t) - now()) / 1000)); return Math.floor(n / 60) + ':' + String(n % 60).padStart(2, '0'); };
  function button(action, id, label, disabled = false) {
    return '<button class="btn' + (action === 'off' ? ' ag-danger' : '') + '" data-focus data-fid="ag-' + esc(action + '-' + id) + '" data-ag-action="' + action + '" data-ag-id="' + esc(id) + '"' + (S.busy || disabled ? ' disabled' : '') + '>' + esc(label) + '</button>';
  }
  function pairingHtml() {
    if (!permitted('settings')) return '';
    const windowOpen = future(S.windowUntil);
    const cards = S.pairs.filter(p => future(p.expiresAt) && !consumed.has(p.id)).map(p => {
      const valid = canonicalFingerprint(p.fingerprint);
      const allowed = valid && Array.isArray(p.scopes) && p.scopes.length > 0 && p.scopes.every(s => Object.hasOwn(scopes, s));
      const name = names.get(p.id) ?? (S.agents.find(a => a.clientId === p.clientId)?.name || (/chatgpt/i.test(p.clientId) ? 'Dot' : ''));
      return '<article class="ag-card"><h4>Approve this agent?</h4>' + (p.clientName || p.displayName ? '<p>'+esc(p.clientName || p.displayName)+'</p>' : '') + '<p>It can: ' + (p.scopes || []).map(s => esc(scopes[s] || s)).join(' · ') + '</p>' + (valid ? '<p class="ag-fingerprint" aria-label="' + esc(p.fingerprint.split('·').join(' ')) + '">' + esc(p.fingerprint) + '</p>' : '<p>These words are unavailable. Deny this sign-in.</p>') + '<p>Only approve if Dot’s page shows these same four words.</p><label>Name <input data-focus data-ag-name="' + esc(p.id) + '" maxlength="24" value="' + esc(name) + '"></label><p>Expires ' + esc(time(p.expiresAt)) + ' · ' + left(p.expiresAt) + ' left</p>' + (!allowed ? '<p>This sign-in asks for something Flight Day doesn’t allow. Deny it.</p>' : button('approve', p.id, 'Approve', !windowOpen || !name.trim())) + button('deny', p.id, 'Deny', !windowOpen) + '</article>';
    }).join('');
    return (windowOpen ? '<p><b>Pairing is open for 10 minutes.</b> On Dot’s side, connect Flight Day and sign in. Its page will show four words.</p><p>' + left(S.windowUntil) + ' left</p>' + button('extend', '', 'Extend pairing') + button('stop', '', 'Stop') : '') + '<p role="status">' + esc(S.pairMessage) + '</p>' + cards;
  }
  function reminder(a) {
    const end = Date.parse(a.grantExpiresAt), expired = a.state === 'reconsent_required' || Number.isFinite(end) && end <= now();
    if (!expired && Object.hasOwn(a, 'warning') && a.warning === null) return '';
    if (!expired && (!Number.isFinite(end) || end - now() > 72 * 3600000 || (dismissed.get(a.id) || 0) > now())) return '';
    return '<p class="ag-warning">' + esc(a.name) + (expired ? '’s access ended · pair again' : '’s access ends ' + day(end) + ' at ' + time(end) + ' · pair again in Settings → Agents') + ' ' + button('pair', a.id, 'Pair now') + (!expired ? button('dismiss', a.id, 'Dismiss for 24 hours') : '') + '</p>';
  }
  function activityHtml() {
    const actions = { 'light.set': 'Changed a light', 'light.scene': 'Set a scene', 'thermostat.set_mode': 'Changed thermostat mode', 'comfort.nudge': 'Adjusted a temperature target', 'goodnight.start': 'Started Goodnight', 'alarm.set_day': 'Changed a weekday alarm', 'schedule.set_tomorrow_wake': 'Changed tomorrow’s wake', 'schedule.clear_tomorrow_wake': 'Cleared tomorrow’s wake change', 'vacuum.clean_rooms': 'Started a room clean', 'vacuum.dock': 'Sent the vacuum home', 'vacuum.pause': 'Paused the vacuum', 'note.post': 'Posted a note', 'note.clear': 'Cleared a note', 'house.ping': 'Checked the connection', undo: 'Undid a change' };
    const outcomes = { done: 'Done', undone: 'Undone', denied: 'Not allowed', refused: 'Refused', rejected: 'Refused', failed: 'Could not verify', expired: 'Expired', pending_confirm: 'Waiting for approval', noop: 'Already set' };
    let previous = '';
    return S.activity.map(r => {
      const date = day(r.at), heading = date !== previous ? '<h5>'+esc(date)+'</h5>' : ''; previous = date;
      const name = S.agents.find(a=>a.id===r.agent)?.name || 'Agent';
      return heading + '<p>'+esc(time(r.at)+' · '+name+' · '+(actions[r.action] || 'House request')+' · '+(outcomes[r.decision] || 'Recorded')) + (r.undo?.available && future(r.undo.until) ? button('undo', r.requestId, r.action === 'vacuum.clean_rooms' ? 'Send it home' : 'Undo') : '')+'</p>';
    }).join('') || '<p>No activity reported</p>';
  }
  function settingsBody() {
    if (!permitted('settings')) return '';
    if (!S.selected) return button('select', '', 'Agents · ' + statusLabel(S.status));
    return '<section class="ag-settings"><h3>Agents</h3>' + button('back', '', 'All integrations') + '<p>Agents can ask; house rules decide · ' + esc(statusLabel(S.status)) + '</p>' + button('enabled', '', S.status === 'off' ? 'Turn on agent control' : 'Turn off agent control') + button('pair', '', 'Pair an agent') + pairingHtml() + S.agents.map(a => '<article class="ag-card"><h4>' + esc(a.name) + '</h4><p>' + esc(a.kind === 'relay' ? 'Via relay' : 'Local agent') + ' · ' + (a.enabled ? 'On' : 'Off') + '</p>' + reminder(a) + (!a.grantExpiresAt ? '<p>Waiting for the agent’s first request</p>' : '') + (future(a.askFirstUntil) ? '<p>Asks before every action until ' + day(a.askFirstUntil) + ' at ' + time(a.askFirstUntil) + '</p>' : '') + button('toggle', a.id, a.enabled ? 'Turn off' : 'Turn on') + button(future(a.pausedUntil) ? 'resume' : 'pause', a.id, future(a.pausedUntil) ? 'Resume' : 'Pause for 1 hour') + button('ask', a.id, 'Ask first for everything · ' + (a.askFirst ? 'On' : 'Off'), future(a.askFirstUntil)) + button('pair', a.id, 'Pair ' + a.name + ' again') + '</article>').join('') + '<h4>Activity · last 30 days</h4>' + activityHtml() + button('off', '', 'Turn off all agents') + '</section>';
  }
  function confirmDetail(p) {
    const params = p.params || {}, m = O.views?.sleepModel?.();
    const days = {mon:'Monday',tue:'Tuesday',wed:'Wednesday',thu:'Thursday',fri:'Friday',sat:'Saturday',sun:'Sunday'};
    switch (p.action) {
      case 'thermostat.set_mode': {
        const mode = O.data?.state?.climate?.mode;
        return ['heat','cool','off'].includes(mode) ? 'Now '+mode[0].toUpperCase()+mode.slice(1) : '';
      }
      case 'alarm.set_day': return days[params.day] ? 'Every '+days[params.day]+' until you change it' : '';
      case 'goodnight.start': return ['Lights off',m?.sound ? (/^off$/i.test(m.sound) ? 'Sleep sound off' : m.sound+' sleep sound') : 'Selected sleep sound',m?.master && m?.target?.on && m?.target?.at ? 'Alarm '+time(m.target.at)+' stays set' : 'Alarm settings stay unchanged'].join(' · ');
      case 'light.set': return quiet() ? 'It’s night, so this needs your OK' : 'This change needs your OK';
      case 'vacuum.clean_rooms': return 'Selected rooms: '+(Array.isArray(params.rooms) ? params.rooms.map(r=>String(r).replaceAll('_',' ')).join(', ') : 'not reported');
      case 'schedule.set_tomorrow_wake': case 'schedule.clear_tomorrow_wake': return 'Tomorrow only · weekly wake times stay the same';
      case 'comfort.nudge': return 'Changes the temperature target only · Thermostat Off stays Off';
      case 'note.post': return 'Note: “'+String(params.text || '').slice(0,80)+'”';
      default: return '';
    }
  }
  function confirmHeadline(p) {
    return String(p.headline || 'An agent requests a house change').replace(/\b([01]\d|2[0-3]):([0-5]\d)\b/g,(_,h,m)=>(+h%12||12)+':'+m+' '+(+h<12?'AM':'PM'));
  }
  function confirms() {
    if (!permitted('confirm')) return '';
    return S.pending.filter(p => future(p.expiresAt)).map(p => '<article class="ag-card ag-confirm"><h3>' + esc(confirmHeadline(p)) + '</h3>' + (confirmDetail(p) ? '<p>'+esc(confirmDetail(p))+'</p>' : '') + (p.reasonQuoted ? '<p class="ag-reason">' + esc(p.agent?.name || 'Agent') + ' says: “' + esc(String(p.reasonQuoted).slice(0, 120)) + '”</p>' : '') + button('allow', p.requestId, 'Allow') + button('deny-confirm', p.requestId, 'Don’t allow') + '<p>Expires ' + time(p.expiresAt) + ' · ' + left(p.expiresAt) + ' left · Agent control</p></article>').join('');
  }
  function linesHtml(surface = 'home') {
    if (!permitted('settings')) return '';
    return S.lines.filter(l => l.source !== 'flightday_agents' && l.show?.includes(surface) && (!l.until || future(l.until)) && (l.source !== 'flightday_activity' || now() - Date.parse(l.at) < 600000)).map(l => '<p>' + (l.label ? '<small>'+esc(l.label)+'</small> · ' : '') + esc(l.text) + (surface === 'home' && l.undo?.available && future(l.undo.until) ? ' · ' + button('undo', l.requestId, l.undoLabel || 'Undo') : '') + '</p>').join('') + S.agents.map(a => (future(a.pausedUntil) ? '<p>'+esc(a.name)+' paused · '+button('resume',a.id,'Resume')+'</p>' : '')+reminder(a)).join('');
  }
  function homeBody() { return (confirms() + linesHtml() + ((permitted('confirm') || permitted('settings')) && S.message ? '<p role="status">' + esc(S.message) + '</p>' : '')); }
  function draw() {
    O.views?.syncLayouts?.();
    if (messageUntil && now() >= messageUntil) { S.message = ''; messageUntil = 0; }
    if (S.pending.some(p => !future(p.expiresAt))) { S.pending = S.pending.filter(p => future(p.expiresAt)); S.message = 'Expired · nothing changed'; messageUntil = now()+600000; }
    for (const [attr, render] of [['data-ag-settings', settingsBody], ['data-ag-home', homeBody], ['data-ag-briefing', () => linesHtml('briefing')]]) {
      document.querySelectorAll('[' + attr + ']').forEach(root => {
        const html = render();
        root.classList.toggle('ag-dim', quiet());
        if (root.innerHTML === html) return;
        const active = root.contains(document.activeElement) && document.activeElement.matches('[data-ag-name]') ? document.activeElement : null;
        const editing = active ? { id: active.dataset.agName, start: active.selectionStart, end: active.selectionEnd } : null;
        const paint = () => { root.innerHTML = html; root.hidden = !html; };
        if (O.focus?.preserve) O.focus.preserve(root, paint); else paint();
        if (editing) {
          const input = [...root.querySelectorAll('[data-ag-name]')].find(el => el.dataset.agName === editing.id);
          if (input) { input.focus({preventScroll:true}); input.setSelectionRange(editing.start, editing.end); }
        }
      });
    }
  }
  function clear() { S.available = false; S.agents = []; S.pending = []; S.pairs = []; S.lines = []; S.activity = []; S.windowUntil = null; S.message = ''; S.pairMessage = ''; names.clear(); consumed.clear(); closeStream(); }
  async function refresh() {
    if (refreshing) { rerun = true; return; }
    refreshing = true; const generation = epoch;
    try {
      const r = await transport('agents');
      if (generation !== epoch) return;
      if (!r.ok || r.data?.featureEnabled === false || r.data?.feature_disabled === true) { clear(); draw(); return; }
      if (!Array.isArray(r.data?.agents)) { clear(); draw(); return; }
      S.available = true; S.agents = r.data.agents; S.status = r.data.status;
      const paths = ['pending', 'activity', 'lines', ...(future(S.windowUntil) ? ['pair'] : [])];
      const replies = await Promise.all(paths.map(p => transport(p)));
      if (generation !== epoch) return;
      replies.forEach((r, i) => { const key = { pending: 'pending', activity: 'activity', lines: 'lines', pair: 'pairs' }[paths[i]]; S[key] = r.ok ? r.data?.[paths[i] === 'pair' ? 'pending' : paths[i]] || [] : []; if (paths[i] === 'pair' && !r.ok && [404,410].includes(r.status)) { S.windowUntil = null; S.pairMessage = 'Pairing is closed. Tap Pair an agent to open it again.'; } });
      if (!future(S.windowUntil) && S.windowUntil) { S.windowUntil = null; const hadPair = S.pairs.length; S.pairs = []; S.pairMessage = hadPair ? errorCopy({data:{error:{code:'expired'}}},true) : 'No sign-in arrived. Nothing was paired.'; }
      draw(); connectStream();
    } catch (_) { clear(); draw(); } finally { refreshing = false; if (rerun) { rerun = false; refresh(); } }
  }
  async function action(kind, id) {
    if (S.busy || !permitted(['allow', 'deny-confirm'].includes(kind) ? 'confirm' : 'settings')) return;
    if (kind === 'select' || kind === 'back') { S.selected = kind === 'select'; draw(); return; }
    let path, body, method = 'POST', pairing = false, pairAgain = false, pairName = 'Agent';
    const a = S.agents.find(a => a.id === id);
    if (kind === 'pair' || kind === 'extend') { path = 'pair/window'; if (kind === 'pair') pairAgent = id || ''; body = { by: identity(), ...(pairAgent ? { agent: pairAgent } : {}) }; pairing = true; S.selected = true; }
    else if (kind === 'stop') { path = 'pair/window'; method = 'DELETE'; pairing = true; }
    else if (['approve', 'deny'].includes(kind)) {
      const p = S.pairs.find(p => p.id === id);
      if (!p || !future(S.windowUntil) || !future(p.expiresAt) || consumed.has(id)) return;
      if (kind === 'approve' && (!canonicalFingerprint(p.fingerprint) || !p.scopes?.length || !p.scopes.every(s => Object.hasOwn(scopes, s)))) return;
      pairAgain = !!S.agents.find(a => a.clientId === p.clientId && (a.pairedAt || a.grantExpiresAt || a.grantFamilies?.length));
      const name = names.get(id) ?? (S.agents.find(a => a.clientId === p.clientId)?.name || (/chatgpt/i.test(p.clientId) ? 'Dot' : ''));
      pairName = name.trim() || 'Agent';
      if (kind === 'approve' && (!name.trim() || name.length > 24)) return;
      // Explicit documented alias binds exactly the values the person compared.
      path = 'pair/' + kind; pairing = true;
      body = { pendingId: p.id, by: identity(), ...(kind === 'approve' ? { clientId: p.clientId, fingerprint: p.fingerprint, name: name.trim() } : {}) };
      consumed.add(id);
    } else if (['allow', 'deny-confirm'].includes(kind)) {
      if (!S.pending.some(p => p.requestId === id && future(p.expiresAt))) return;
      path = 'pending/' + encodeURIComponent(id); body = { decision: kind === 'allow' ? 'allow' : 'deny', by: identity() };
    } else if (kind === 'undo') {
      const r = [...S.activity, ...S.lines].find(r => r.requestId === id && r.undo?.available && future(r.undo.until));
      if (!r) return;
      path = 'activity/' + encodeURIComponent(id) + '/undo'; body = { by: identity() };
    } else if (kind === 'off') { path = 'revoke-all'; body = { by: identity() }; }
    else if (kind === 'enabled') { path = 'agents'; method = 'PATCH'; body = { enabled: S.status === 'off' }; }
    else if (a && ['pause', 'resume', 'toggle', 'ask', 'dismiss'].includes(kind)) {
      path = 'agents/' + encodeURIComponent(id); method = 'PATCH';
      body = kind === 'toggle' ? { enabled: !a.enabled } : kind === 'ask' ? { askFirst: !a.askFirst } : kind === 'dismiss' ? { dismissWarning: true } : { [kind]: true };
      if (kind === 'ask' && future(a.askFirstUntil)) return;
    } else return;
    if (kind === 'pair' && !O.app?.settings) O.app?.openAgentSettings?.();
    S.busy = true; draw();
    const generation = epoch;
    try {
      const r = await transport(path, method, body);
      if (generation !== epoch) return;
      let message = r.ok ? 'Saved' : errorCopy(r, pairing);
      if (r.ok && (kind === 'pair' || kind === 'extend')) { S.windowUntil = r.data.expiresAt; message = ''; }
      if (r.ok && kind === 'stop') { message = S.pairs.length ? 'Pairing stopped. Nothing was paired.' : 'No sign-in arrived. Nothing was paired.'; S.windowUntil = null; S.pairs = []; }
      if (r.ok && ['approve', 'deny'].includes(kind)) { S.windowUntil = null; S.pairs = []; names.clear(); message = kind === 'deny' ? 'Denied · nothing was paired.' : pairAgain ? pairName+' is paired again. Its new access expiry appears after its first request.' : pairName+' is paired. For the next 48 hours it asks before every action. Access expiry appears after its first request.'; }
      if (r.ok && kind === 'deny-confirm') message = 'Not allowed · nothing changed';
      if (r.ok && kind === 'allow') message = r.data?.result?.status === 'done' ? 'Done · ' + r.data.result.message : r.data?.result?.message || 'Change not confirmed';
      if (r.ok && kind === 'undo') { const result = r.data?.result || r.data; message = result?.status === 'undone' ? 'Undo confirmed' : result?.message || 'Undo could not be verified. Check the house before trying again.'; }
      if (r.ok && kind === 'off') message = 'All agents turned off. Pair again to restore access.';
      if (r.ok && kind === 'dismiss') dismissed.set(id, Math.min(now() + 86400000, Date.parse(a.grantExpiresAt)));
      if (!r.ok && r.data?.error?.code === 'ambiguous') consumed.delete(id);
      if (pairing) S.pairMessage = message; else { S.message = message; messageUntil = now()+600000; }
      if (['allow', 'deny-confirm'].includes(kind)) S.pending = S.pending.filter(p => p.requestId !== id);
      await refresh();
    } catch (_) { if (pairing) S.pairMessage = errorCopy(null, true); else S.message = errorCopy(null); } finally { S.busy = false; draw(); }
  }
  function closeStream() { clearTimeout(retry); if (socket) { socket.onclose = socket.onmessage = socket.onerror = null; socket.close(); socket = null; } }
  function connectStream() {
    if (socket || !S.available || transport !== request || !lanBase()) return;
    try {
      // The implemented hub accepts prefs auth as a WS query, never in storage/logs.
      socket = new WebSocket(lanBase().replace(/^http/, 'ws') + '/v1/stream?token=' + encodeURIComponent(O.config.get('wallhub.token')));
      socket.onmessage = e => { try { const m = JSON.parse(e.data); if (['agent', 'resync', 'snapshot'].includes(m.topic)) refresh(); } catch (_) {} };
      socket.onclose = () => { socket = null; retry = setTimeout(() => { refresh(); }, 10000); };
      socket.onerror = () => socket?.close();
    } catch (_) { socket = null; }
  }
  const A = O.agents = { state: S, action, refresh, topRows: () => homeBody() ? (permitted('confirm') && S.pending.some(p=>future(p.expiresAt)) ? Math.min(70, Math.max(52, Math.ceil(320 / Math.max(400, window.innerHeight - 120) * 120))) : 24) : 0, draw, quiet, permitted, admin, lanBase, errorCopy, settingsHtml: () => '<div data-ag-settings>' + settingsBody() + '</div>', homeHtml: () => '<div data-ag-home class="ag-home'+(quiet()?' ag-dim':'')+'">' + homeBody() + '</div>', briefingHtml: () => '<div data-ag-briefing>' + linesHtml('briefing') + '</div>', menuHtml: () => permitted('settings') && O.mode === 'panel' ? button('off', '', 'Turn off all agents') : '', install(fake) { epoch++; clear(); transport = fake || request; }, start() { if (started) return; started = true; refresh(); setInterval(draw, 1000); setInterval(() => { if (!document.hidden) refresh(); }, 5000); } };
  document.addEventListener('click', e => { const b = e.target.closest('[data-ag-action]'); if (!b || b.disabled) return; e.preventDefault(); e.stopImmediatePropagation(); action(b.dataset.agAction, b.dataset.agId); });
  document.addEventListener('input', e => { if (e.target.matches('[data-ag-name]')) { names.set(e.target.dataset.agName, e.target.value); const card = e.target.closest('.ag-card'); const b = card?.querySelector('[data-ag-action="approve"]'); if (b) b.disabled = S.busy || !e.target.value.trim(); } });
  document.addEventListener('keydown', e => { if (e.target.matches('[data-ag-name]')) e.stopImmediatePropagation();
    else if (e.target.closest('[data-ag-settings]') && S.selected && ['Escape', 'BrowserBack', 'Backspace'].includes(e.key)) { e.preventDefault(); e.stopImmediatePropagation(); S.selected = false; draw(); } }, true);
  O.data?.on(() => draw());
  O.config.on(path => { if (['wallhub.url', 'wallhub.token', 'house', 'screen.id', 'room', 'demo'].includes(path)) { epoch++; clear(); draw(); if (started) refresh(); } });
})();
