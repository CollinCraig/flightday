/* FE-W6 boundary: FE-W7 supplies discover; FE-W8 supplies oauth + secure credential storage. */
(function () {
  'use strict';
  const O=window.OW, fail=code=>Object.assign(new Error(code),{code});
  function normalize(value){
    let text=String(value).trim();if(!/^https?:\/\//i.test(text))text='http://'+text;
    const u=window.FlightDayHaURL?.enabled()?window.FlightDayHaURL.validate(text):new URL(text);if(!['http:','https:'].includes(u.protocol)||u.username||u.password||u.search||u.hash)throw fail('invalid_address');
    if(!u.port&&u.protocol==='http:')u.port='8123';u.pathname='/';return u.origin;
  }
  class Transport {
    constructor(){this.url='';this.pending=new Map();this.serial=0;}
    async probe(address){const url=normalize(address);if(window.FlightDayHaURL?.enabled())window.FlightDayHaURL.select(url);if(window.FlightDayHaURL?.enabled())await O.onboardingNative?.selectHaUrl?.(url);const r=await fetch(url+'/manifest.json',{...(window.FlightDayHaURL?.enabled()?{redirect:'error'}:{}),signal:AbortSignal.timeout(7000)});if(!r.ok)throw fail('unreachable');const m=await r.json();return {url,name:m.name||'Home Assistant',version:m.version||null};}
    discover(onHouse){let stopped=false;if(!window.FlightDayHaURL?.enabled())this.probe('http://homeassistant.local:8123').then(h=>{if(!stopped)onHouse(h);}).catch(()=>{});const stop=O.onboardingNative?.discover?.('_home-assistant._tcp',h=>{if(!stopped)onHouse(h);});return ()=>{stopped=true;stop?.();};}
    async http(path,init={}){if(window.FlightDayHaURL?.enabled())window.FlightDayHaURL.request(this.url+path,this.url);const r=await fetch(this.url+path,{...init,...(window.FlightDayHaURL?.enabled()?{redirect:'error'}:{}),signal:AbortSignal.timeout(10000)});let body;try{body=await r.json();}catch(_){throw fail('unreachable');}if(!r.ok){const error=fail(body.code||body.error?.code||body.error||'unreachable'),header=r.headers?.get('Retry-After');if(header){const seconds=Number(header);error.retryAfter=Number.isFinite(seconds)?Math.max(0,seconds):Math.max(0,Math.ceil((Date.parse(header)-Date.now())/1000));}throw error;}return body;}
    pairStart(secret,name,kind){return this.http('/api/flightday/pair/start',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({secret,name_hint:name,kind,platform:kind==='tv'?'android_tv':'android',app_version:'2.0.0'})});}
    pairPoll(code,secret){return this.http('/api/flightday/pair/poll?code='+encodeURIComponent(code.replace('-','')),{headers:{'X-Flightday-Pair-Secret':secret}});}
    async connect(token){
      if(window.FlightDayHaURL?.enabled())window.FlightDayHaURL.select(this.url);if(window.FlightDayHaURL?.enabled())await O.onboardingNative?.selectHaUrl?.(this.url);this.close();this.principal=this.nextPrincipal;const ws=this.ws=new WebSocket(this.url.replace(/^http/,'ws')+'/api/websocket');
      await new Promise((resolve,reject)=>{const timer=setTimeout(()=>{ws.close();reject(fail('unreachable'));},10000);ws.onmessage=e=>{const m=JSON.parse(e.data);if(m.type==='auth_required')ws.send(JSON.stringify({type:'auth',access_token:token}));else if(m.type==='auth_ok'){clearTimeout(timer);resolve();}else if(m.type==='auth_invalid'){clearTimeout(timer);reject(fail('not_signed_in'));}else if(m.id){const p=this.pending.get(m.id);if(p){this.pending.delete(m.id);clearTimeout(p.timer);m.success?p.resolve(m.result):p.reject(fail(m.error?.code||'unreachable'));}}};ws.onerror=()=>{clearTimeout(timer);reject(fail('unreachable'));};ws.onclose=()=>{for(const p of this.pending.values()){clearTimeout(p.timer);p.reject(fail('unreachable'));}this.pending.clear();};});
    }
    request(message){return this.sendRequest(message).then(value=>{if(message.type==='flightday/info'){this.principal=value?.principal;this.legacyV2=value?.legacy_v2===true;}return value;});}
    sendRequest(message){if(this.principal==='screen'&&!O.screenCommandAllowed?.(message))return Promise.reject(fail('policy_denied'));const client=O.data?.provider?.client;if(!this.ws&&client?.ready&&client.kind!=='standalone'&&client.p?.base===this.url)return client.ask(message);return new Promise((resolve,reject)=>{if(this.ws?.readyState!==1)return reject(fail('not_signed_in'));const id=++this.serial,timer=setTimeout(()=>{this.pending.delete(id);reject(fail('unreachable'));},10000);this.pending.set(id,{resolve,reject,timer});this.ws.send(JSON.stringify({...message,id}));});}
    async deleteAdminRefreshToken(){if(this.legacyV2===true||O.config.get('ha.flavor')==='house'||O.config.get('house')?.screens?.some(s=>s.legacy_id)||O.onboardingNative?.credential?.houseMigration)throw fail('legacy_revoke_forbidden');const tokens=await this.request({type:'auth/refresh_tokens'}),current=tokens.filter(t=>t.is_current);if(current.length!==1)throw fail('not_signed_in');return this.request({type:'auth/delete_refresh_token',refresh_token_id:current[0].id});}
    oauth(){if(!O.onboardingNative?.oauth)throw fail('oauth_unavailable');return O.onboardingNative.oauth(this.url);}
    async credentials(token,screen,principal='person',authMethod='token'){if(!O.onboardingNative?.storeCredential)throw fail('credential_storage_unavailable');await O.onboardingNative.storeCredential({url:this.url,token,screen,principal,authMethod});this.nextPrincipal=principal;}
    close(){this.ws?.close();this.ws=null;}
  }
  O.onboardingTransport={Transport,normalize};
})();
