/* Screen credentials: persist candidates before auth; discard the old token only after auth_ok. */
(function(){
'use strict';
const O=window.OW,MAX_AGE=90*86400000,failedRotations=new Set();let writes=0;
const fail=code=>Object.assign(new Error(code),{code});
const uuid=()=>{if(crypto.randomUUID)return crypto.randomUUID();const b=crypto.getRandomValues(new Uint8Array(16));b[6]=(b[6]&15)|64;b[8]=(b[8]&63)|128;const h=Array.from(b,x=>x.toString(16).padStart(2,'0')).join('');return h.slice(0,8)+'-'+h.slice(8,12)+'-'+h.slice(12,16)+'-'+h.slice(16,20)+'-'+h.slice(20);};
const validId=id=>typeof id==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id);
class Credentials {
 constructor(client){this.c=client;this.p=client.p;this.job=null;this.failedMigration=false;}
 get record(){return this.saved||O.onboardingNative?.credential||null;}
 get version(){return this.c.version+':'+(O.host?.info?.versionCode||'');}
 rotation(){return {at:Date.now(),version:this.version,url:this.p.base,screenId:this.c.info.screen_id};}
 due(){const r=this.record?.rotation||O.config.get('ha.credentialRotation');return !r||r.url!==this.p.base||r.screenId!==this.c.info.screen_id||r.version!==this.version||!Number.isFinite(r.at)||r.at>Date.now()||Date.now()-r.at>=MAX_AGE;}
 houseScreen(){
  const saved=O.config.get('house')?.screens||[],id=O.config.get('screen.id'),room=String(O.config.get('room')||'').toLowerCase().replaceAll(' ','_');
  const candidates=id?saved.filter(s=>s.id===id||s.legacy_id===id):saved.filter(s=>s.kind===O.mode&&(!O.isTV||s.area===room));
  if(candidates.length!==1)return null;
  const old=candidates[0];return this.c.model?.config.screens.find(s=>s.id===old.id||old.legacy_id&&s.legacy_id===old.legacy_id)||null;
 }
 safe(screen){
  const a=O.app;if(a?.night||a?.shutdown||a?.seq||a?.briefAlarm||this.c.setting('sleep_mode')?.state!=='off')return false;
  if(!O.isTV)return true;
  const now=O.now(),minute=now.getHours()*60+now.getMinutes();
  if(minute>=510&&minute<555||now.getHours()>=21||now.getHours()<6||!screen?.tv)return false;
  const presence=this.c.presenceSnapshot();
  // The same local evidence as the HA heartbeat: foreground + input younger than 300s is in use.
  if(presence.foreground!==false&&!(presence.foreground===true&&Number.isFinite(presence.last_input_s)&&presence.last_input_s>=300))return false;
  const tv=this.p.states[screen.tv],role=this.c.model.config.roles.tvs.find(t=>t.media_player===screen.tv),streamer=role?.streamer&&this.p.states[role.streamer];
  const fresh=s=>{const at=Date.parse(s?.last_updated||s?.last_changed);return Number.isFinite(at)&&Date.now()-at>=0&&Date.now()-at<=180000;};
  const homes=['app.flightday','com.google.android.apps.tv.launcherx','com.google.android.tvlauncher','com.spocky.projengmenu'];
  const idleTV=fresh(tv)&&!tv.attributes?.media_title&&(['off','standby'].includes(tv.state)||['on','idle'].includes(tv.state)&&homes.includes(tv.attributes?.app_id));
  return idleTV&&(!role?.streamer||fresh(streamer)&&['off','standby','idle'].includes(streamer.state)&&!streamer.attributes?.media_title);
 }
 async store(record){
  writes++;try{if(window.FlightDayHaURL?.enabled())window.FlightDayHaURL.validate(record.url);await O.onboardingNative.storeCredential(record);this.saved=record;
   O.config.set('ha.credentialRotation',record.rotation);O.config.set('ha.paired',record.principal==='screen');
  }finally{writes--;}
 }
 maintain(){
  if(this.job)return this.job;
  const c=this.c;
  if(!c.ready||c.contract!==3||c.readOnly||O.demo?.active||O.onboardingBrowser?.active||!O.onboardingNative?.storeCredential)return Promise.resolve(false);
  this.job=this.run().catch(()=>false).finally(()=>{this.job=null;});return this.job;
 }
 async run(){
  const c=this.c,epoch=c.epoch,check=()=>{if(epoch!==c.epoch||!c.ready)throw fail('closed');};
  await O.onboardingNative.ready;check();
  if(this.record?.url&&this.record.url!==this.p.base)return false;
  if(this.record?.houseMigration||c.info.principal==='admin'&&(c.houseSwitch||O.haClient.isHouse())){
   if(!O.houseSwitchMigration)throw fail('update_required');
   if(((this.record?.houseMigration?.phase==='complete'&&c.switchStateSeen!=='final')||(this.record?.houseMigration?.phase==='final'&&this.record.houseMigration.finalLogged))&&c.info.principal==='screen'){const result=await this.migrateHouse();if(result==='complete'&&['live','final'].includes(c.switchStateSeen))return this.rotate(check);return result;}
   return this.migrateHouse();
  }
  if(this.record?.pendingAdmin&&(c.info.legacy_v2===true||O.config.get('ha.flavor')==='house'||O.config.get('house')?.screens?.some(s=>s.legacy_id)))return false; // preserve older sealed house journals; never delete before final
  if(this.record?.pendingAdmin){
   if(this.failedMigration||!this.safe(this.record.screen))return false;
   try{await this.cleanPending(check);return true;}catch(_){this.failedMigration=true;return false;}
  }
  if(c.info.principal==='screen')return this.rotate(check);
  return false;
 }
 async migrateHouse(){
  const c=this.c,p=this.p,N=O.onboardingNative,API=O.houseSwitchMigration;
  let admin,screenTransport;
  const saved=this.record?.houseMigration,screen=saved?.screen||this.houseScreen();
  if(!screen?.legacy_id||! /^[a-z0-9-]{1,40}$/.test(screen.legacy_id))throw fail('invalid_legacy_id');
  const transport=async(token,principal)=>{const t=new O.onboardingTransport.Transport();t.url=p.base;t.nextPrincipal=principal;try{await t.connect(token);}catch(e){t.close();throw e;}t.principal=principal;return t;};
  const getAdmin=async j=>{if(admin)return admin;const t=await transport(j.old.token,'admin');try{const info=await t.request({type:'flightday/info'});if(info.principal!=='admin')throw fail('admin_required');}catch(e){t.close();throw e;}return admin=t;};
  const getScreen=async j=>{
   if(screenTransport)return screenTransport;
   const t=await transport(j.candidate.token,'screen');
   try{const info=await t.request({type:'flightday/info'});if(info.principal!=='screen'||info.screen_id!==j.candidate.screen.id)throw fail('pair_identity_mismatch');if(!['live','final'].includes(info.switch_state)||info.legacy_hold===true)throw fail('switch_not_live');}
   catch(e){t.close();throw e;}return screenTransport=t;
  };
  const persist=async(j,forceOld=false)=>{
   const next=JSON.parse(JSON.stringify(j));next.screen=screen;
   const active=!forceOld&&['authenticated','active','complete','finalizing','final'].includes(j.phase);
   await this.store({url:p.base,token:active?j.candidate.token:j.old.token,principal:active?'screen':'admin',...(active?{screen:j.candidate.screen,rotation:{...this.rotation(),screenId:j.candidate.screen.id}}:{screen}),houseMigration:next});
  };
  const http=async(url,options)=>{const ctl=new AbortController(),timer=setTimeout(()=>ctl.abort(),10000);try{const r=await fetch(url,{...options,signal:ctl.signal,redirect:'error'}),v=await r.json();if(!r.ok){const e=fail(v.code||v.error||'pairing_failed'),retry=Number(r.headers?.get('Retry-After'));if(Number.isFinite(retry)&&retry>0)e.retryAfter=retry;throw e;}return v;}finally{clearTimeout(timer);}};
  const freshInfo=async()=>{
   const record=this.record,j=record?.houseMigration,candidate=['candidate','authenticated','active','complete','finalizing','final'].includes(j?.phase)&&j?.candidate;
   const t=await transport(candidate?.token||record?.token||p.token,candidate?'screen':record?.principal||c.info?.principal);
   try{const value=await t.request({type:'flightday/info'});if(c.noteSwitchState)c.noteSwitchState(value?.switch_state);else c.switchStateSeen=['installed','shadow','engine_live','live','final'].includes(value?.switch_state)?value.switch_state:null;return value;}finally{t.close();}
  };
  const requireLive=async(principal)=>{const value=await freshInfo();if(!value||!['live','final'].includes(value.switch_state)||value.legacy_hold===true)throw fail('switch_not_live');if(principal&&value.principal!==principal)throw fail('admin_required');if(!c.ready||!this.safe(screen))throw fail('deferred');};
  const adapter={screen,info:freshInfo,safe:async()=>c.ready&&this.safe(screen),
   load:async()=>this.record?.houseMigration||null,save:persist,
   oldCredential:async()=>({token:p.token,hubURL:O.config.get('wallhub.url'),hubToken:O.config.get('wallhub.token')}),
   secret:()=>{const b=new Uint8Array(32);crypto.getRandomValues(b);return btoa(String.fromCharCode(...b)).replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'');},
   start:async j=>{await requireLive('admin');return http(p.base+'/api/flightday/pair/start',{method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+j.old.token},body:JSON.stringify({secret:j.secret,name_hint:screen.name,kind:screen.kind,platform:screen.platform,app_version:c.version,legacy_id:j.legacy_id})});},
   approve:async j=>{const t=await getAdmin(j);await requireLive();return t.request({type:'flightday/pair/approve',code:j.code.replaceAll('-',''),name:screen.name,area:screen.area,kind:screen.kind,control:screen.control,legacy_id:j.legacy_id});},
   waitToPoll:async j=>new Promise(r=>setTimeout(r,Math.max(1,j.poll_interval_s)*1000)),
   poll:async j=>{await requireLive();return http(p.base+'/api/flightday/pair/poll?code='+encodeURIComponent(j.code.replaceAll('-','')),{headers:{'X-Flightday-Pair-Secret':j.secret}});},
   authenticate:async j=>{await p.authenticateCredential(j.candidate.token);await getScreen(j);admin?.close();admin=null;},
   activate:async j=>{p.reconnectCredential(j.candidate.token);},
   hubPrefs:async()=>{const j=this.record.houseMigration;return http(j.old.hubURL.replace(/\/+$/,'')+'/v1/prefs',{headers:{Authorization:'Bearer '+j.old.hubToken}});},
   setPrefs:async j=>{const t=await getScreen(j);await requireLive();return t.request({type:'flightday/screen/prefs/set',prefs:j.prefs,if_absent:true});},
   acceptPrefs:async prefs=>{c.prefs=c.validatePrefs(prefs);p.hub.emit('screen-prefs',c.prefs);},
   eraseLegacyLocal:async()=>{}, // Final is local-only. The server/tool owns all legacy-token revocation.
   log:message=>O.host?.log?.(message),now:()=>new Date().toISOString(),markImported:async j=>O.store.set('housePrefsImported:'+p.base+'|'+j.legacy_id,true)
  };
  try{return await new API.HouseSwitchMigration(adapter).run();}finally{admin?.close();screenTransport?.close();}
 }
 async rollbackHouse(){
  const j=this.record?.houseMigration;if(this.c.finalized?.()||j?.finalSeen||!j?.old?.token||!j.candidate)return false;
  await this.p.authenticateCredential(j.old.token);
  const next={...j,phase:'candidate',candidate:{...j.candidate,token:(this.p.token)}};
  await this.store({url:this.p.base,token:j.old.token,principal:'admin',screen:j.screen,houseMigration:next});
  this.c.info=null;O.config.set('ha.paired',false);this.p.reconnectCredential(j.old.token);return true;
 }
 async rotate(check){
  const c=this.c,key=this.p.base+'|'+c.info.screen_id,record=this.record,pending=record?.pendingRotation;
  // This primary connection has already received auth_ok for the saved candidate.
  if(pending?.token&&this.p.token===pending.token){
   try{await this.promote(record,false);return true;}catch(_){return false;}
  }
  if(failedRotations.has(key)||!pending&&!this.due())return false;
  const base=this.p.base;
  try{
   if(pending&&!validId(pending.rotate_id))throw fail('invalid_rotation');
   const active={...record,url:base,token:this.p.token,principal:'screen',screen:c.model.config.screens.find(s=>s.id===c.info.screen_id),rotation:record?.rotation||O.config.get('ha.credentialRotation')};
   // Commit the id and the OLD token before requesting a one-shot response.
   const intent={...active,pendingRotation:pending||{rotate_id:uuid(),started_at:Date.now()}};
   await this.store(intent);check();if(this.p.base!==base)throw fail('closed');
   const result=await c.ask({type:'flightday/screen/rotate',rotate_id:intent.pendingRotation.rotate_id});check();
   if(result?.rotate_id!==intent.pendingRotation.rotate_id||typeof result.access_token!=='string'||!result.access_token)throw fail('invalid_credential');
   const staged={...active,pendingRotation:{rotate_id:result.rotate_id,started_at:intent.pendingRotation.started_at,issued_at:Date.now(),token:result.access_token,rotation:this.rotation()}};result.access_token=null;
   // The top-level active token remains old. The candidate is encrypted alongside it.
   await this.store(staged);check();if(this.p.base!==base)throw fail('closed');
   await this.p.authenticateCredential(staged.pendingRotation.token,staged.pendingRotation.issued_at);
   // auth_ok retires the old server token, which may close the old websocket/epoch.
   // Promotion must finish even if that expected close has already happened.
   if(this.p.base!==base)throw fail('closed');
   await this.promote(staged,true);return true;
  }catch(_){failedRotations.add(key);return false;}
 }
 async promote(record,reconnect){
  const pending=record.pendingRotation;
  const clean={...record,token:pending.token,rotation:pending.rotation||this.rotation()};delete clean.pendingRotation;
  // A failed cleanup save leaves BOTH tokens recoverable in Keystore. Use the
  // authenticated candidate in memory because the old server token is now retired.
  try{await this.store(clean);}finally{if(reconnect&&!this.p.closed)this.p.reconnectCredential(clean.token);}
 }
 async cleanPending(check){
  if(this.c.info?.legacy_v2===true||O.haClient.isHouse()||O.config.get('ha.flavor')==='house'||O.config.get('house')?.screens?.some(s=>s.legacy_id))throw fail('legacy_revoke_forbidden');
  const record=this.record,transport=new O.onboardingTransport.Transport();transport.url=record.url;
  try{
   try{await transport.connect(record.pendingAdmin.token);check();await transport.request({type:'auth/delete_refresh_token',refresh_token_id:record.pendingAdmin.refreshTokenId});}
   catch(e){if(!['not_signed_in','auth_invalid','invalid_auth'].includes(e.code))throw e;}
   check();const clean={...record};delete clean.pendingAdmin;await this.store(clean);check();
   if(this.c.info.principal!=='screen')this.p.reconnectCredential(clean.token);
  }finally{transport.close();}
 }
}
O.screenCredentials={MAX_AGE,get writing(){return writes>0;},create:client=>new Credentials(client)};
})();

/* Canonical HA URL policy. Gradle generates the native matcher from POLICY below. */
(function(root){
'use strict';
const POLICY = {"authority": "^(?:10\\.(?:0|[1-9][0-9]?|1[0-9]{2}|2[0-4][0-9]|25[0-5])\\.(?:0|[1-9][0-9]?|1[0-9]{2}|2[0-4][0-9]|25[0-5])\\.(?:0|[1-9][0-9]?|1[0-9]{2}|2[0-4][0-9]|25[0-5])|172\\.(?:1[6-9]|2[0-9]|3[01])\\.(?:0|[1-9][0-9]?|1[0-9]{2}|2[0-4][0-9]|25[0-5])\\.(?:0|[1-9][0-9]?|1[0-9]{2}|2[0-4][0-9]|25[0-5])|192\\.168\\.(?:0|[1-9][0-9]?|1[0-9]{2}|2[0-4][0-9]|25[0-5])\\.(?:0|[1-9][0-9]?|1[0-9]{2}|2[0-4][0-9]|25[0-5])|169\\.254\\.(?:0|[1-9][0-9]?|1[0-9]{2}|2[0-4][0-9]|25[0-5])\\.(?:0|[1-9][0-9]?|1[0-9]{2}|2[0-4][0-9]|25[0-5])|100\\.(?:6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\\.(?:0|[1-9][0-9]?|1[0-9]{2}|2[0-4][0-9]|25[0-5])\\.(?:0|[1-9][0-9]?|1[0-9]{2}|2[0-4][0-9]|25[0-5])|\\[(?:f[cd][0-9a-f]{2}|fe[89ab][0-9a-f]):[0-9a-f:]+\\]|(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\\.)+(?:local|ts\\.net))(?::[1-9][0-9]{0,4})?$", "note": "Unencrypted on your local network. Use this address only on a network you trust.", "error": "Use HTTPS, or enter a local Home Assistant address."};
const fail=()=>{throw Object.assign(new Error(POLICY.error),{code:'unsafe_ha_url'});};
function validate(value){
 const text=String(value);let u;try{u=new URL(text);}catch(_){return fail();}
 if(!['http:','https:'].includes(u.protocol)||u.username||u.password||/[\\\s]/.test(text))return fail();
 if(u.protocol==='http:'){
  const raw=/^http:\/\/([^/?#]+)/.exec(text)?.[1];
  if(!raw||raw.includes('xn--')||!new RegExp(POLICY.authority).test(raw)||u.port&&Number(u.port)>65535)return fail();
 }
 return u;
}
function request(value,configured){const u=validate(value);if(u.protocol==='http:'&&(!configured||u.origin!==validate(configured).origin))return fail();return u;}
let selected=null,locked=null;
function select(value){
 const u=validate(value);selected=u.origin;
 // CSP also constrains frame/media loads and WebSocket redirects, which fetch wrappers cannot inspect.
 if(root.document){
  const origin=u.protocol==='http:'?u.origin:'';
  if(locked!==null&&locked!==origin)throw Object.assign(Error('Reopen Flight Day to change the connection address.'),{code:'connection_reload_required'});
  if(locked===null){const meta=root.document.createElement('meta');meta.httpEquiv='Content-Security-Policy';meta.content="default-src https: wss: data: blob: 'unsafe-inline' 'unsafe-eval' "+origin+' '+origin.replace(/^http:/,'ws:')+"; object-src 'none'; form-action 'none'";root.document.head.append(meta);locked=origin;}
 }
 return u;
}
const api={validate,request,select,note:POLICY.note,error:POLICY.error,enabled:()=>root.FlightDayPublicAssets===true||root.OW?.host?.info?.flavor==='public'||root.OW?.host?.info?.flavor!=='house'&&!root.OW?.haClient?.isHouse?.()};
root.FlightDayHaURL=api;
if(root.document&&root.fetch&&root.WebSocket){
 const configured=()=>selected||root.OW?.config?.get('ha.url');
 const originalFetch=root.fetch.bind(root);
 root.fetch=async(value,init={})=>{
  if(!api.enabled())return originalFetch(value,init);
  const text=typeof value==='string'?value:value.url||String(value),u=new URL(text,root.location.href);
  if(u.protocol==='http:'){
   request(text,configured());if(locked===null)select(configured());
   if(root.OW?.onboardingNative?.http){const data=await root.OW.onboardingNative.http({url:u.href,method:init.method||'GET',headers:Object.fromEntries(new Headers(init.headers).entries()),body:init.body||null});return new Response([204,205,304].includes(data.status)?null:data.body,{status:data.status,headers:data.headers});}
  }
  return originalFetch(value,{...init,redirect:'error'});
 };
 const Socket=root.WebSocket;
 root.WebSocket=class extends Socket {
  constructor(value,protocols){
   if(api.enabled()&&String(value).startsWith('ws:')){request(String(value).replace(/^ws:/,'http:'),configured());if(locked===null)select(configured());}
   super(value,...(protocols===undefined?[]:[protocols]));
  }
 };
}
if(typeof module!=='undefined')module.exports=api;
})(typeof window==='undefined'?globalThis:window);
