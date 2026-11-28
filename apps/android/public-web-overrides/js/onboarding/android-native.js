/* Native setup adapter: injected by the flavor builder. Origin-bound RPC; secrets stay out of config persistence. */
(function(){
'use strict';
const O=window.OW,channel=window.FlightDaySetup;if(!channel||O.demo?.active)return;
let serial=0,token='',connection=null;const pending=new Map();
channel.onmessage=event=>{let m;try{m=JSON.parse(event.data);}catch(_){return;}const p=pending.get(m.id);if(!p)return;if(m.event==='discovery'){p.event?.(m.data);return;}if(!p.event){pending.delete(m.id);clearTimeout(p.timer);}if(m.error)p.reject(Object.assign(Error(m.error),{code:m.error}));else p.resolve(m.data);};
function rpc(method,args={},event){const id='setup_'+(++serial);const promise=new Promise((resolve,reject)=>{const timer=event||method==='requestCalendar'?null:setTimeout(()=>{pending.delete(id);reject(Object.assign(Error('Native setup did not answer'),{code:'timeout'}));},15000);pending.set(id,{resolve,reject,event,timer});channel.postMessage(JSON.stringify({id,method,args}));});return {id,promise};}
const get=O.config.get.bind(O.config),set=O.config.set.bind(O.config);
const legacy=()=>O.host?.info?.flavor!=='public'&&O.haClient?.isHouse()?String(get('ha.token')||''):'';
token=legacy();
O.config.get=path=>path==='ha.token'?token:path==='ha'?{...get('ha'),token}:get(path);
O.config.set=(path,value)=>{const legacyHouse=!connection&&O.host?.info?.flavor!=='public'&&O.haClient?.isHouse();if(path==='ha.token'){token=String(value||'');if(legacyHouse)return set(path,token);return;}if(path==='ha'){token=String(value?.token||token);value={...value,token:legacyHouse?token:''};}return set(path,value);};
function apply(value){connection=value;token=value?.token||legacy();if(value){if(value.rotation)set('ha.credentialRotation',value.rotation);if(value.principal==='screen')set('ha.paired',true);set('ha.url',value.url);set('provider','ha');if(value.screen?.id)set('screen.id',value.screen.id);set('ha.token','');}}
const N=O.onboardingNative={
 async storeCredential(value){if(window.FlightDayHaURL?.enabled())window.FlightDayHaURL.validate(value.url);await N.ready;if(await rpc('storeCredential',value).promise!==true)throw Object.assign(Error('Secure sign-in storage did not confirm the save'),{code:'credential_storage_failed'});apply(value);},
 http:args=>rpc("haHttp",args).promise,
 selectHaUrl:url=>rpc("selectHaUrl",{url}).promise,
 get credential(){return connection;},
 discover(service,callback){if(service!=='_home-assistant._tcp')throw Error('Unsupported discovery service');const req=rpc('discover',{},callback);req.promise.catch(()=>{});return ()=>{pending.delete(req.id);rpc('stopDiscovery',{id:req.id}).promise.catch(()=>{});};},
 saveLocalSchedule:record=>rpc('saveLocalSchedule',record).promise,
 loadLocalSchedule:()=>rpc('loadLocalSchedule').promise,
 localMode:enabled=>rpc('localMode',{enabled}).promise,
 requestCalendar:()=>rpc('requestCalendar').promise,
 calendar:(from,to)=>rpc('calendar',{from,to}).promise,
 permissions:()=>rpc('permissions').promise,
 requestHome:()=>rpc('requestHome').promise,
 requestExactAlarm:()=>rpc('requestExactAlarm').promise,
 requestBattery:()=>rpc('requestBattery').promise,
 ready:rpc('loadCredential').promise.then(apply)
};
if(window.FlightDayPublicAssets===true)N.clearCredential=async()=>{
 await N.ready;
 if(await rpc('clearCredential').promise!==true)throw Object.assign(Error('Secure sign-in storage did not confirm removal'),{code:'credential_storage_failed'});
 connection=null;token='';set('ha.token','');
};
N.ready.catch(()=>{});
// No default empty write if Keystore load fails. Setup reports the failure and remains paused.
const start=O.onboarding.start.bind(O.onboarding);
O.onboarding.start=async()=>{try{await N.ready;if(O.standalone?.active()){const record=await N.loadLocalSchedule();if(record)O.standalone.restore(record);}if(connection?.token&&!get('onboarding.complete')){const flow=O.onboarding.flow=new O.onboarding.Flow();flow.step=3;flow.oauthMode=true;flow.screen={...flow.screen,...connection.screen};flow.t.url=connection.url;const done=flow.mount();try{await flow.t.connect(token);await flow.connected();const own=flow.model?.config.screens.find(screen=>screen.id===flow.info?.screen_id);if(own){flow.screen={...own};flow.render();}}catch(error){flow.showError(error);}return done;}}catch(_){const error=document.createElement('p');error.setAttribute('role','alert');error.textContent='Could not open secure sign-in storage · reopen Flight Day to try again';document.body.append(error);return new Promise(()=>{});}return start();};
// Optional permissions are offered after setup, one explicit user action per system prompt.
const act=O.onboarding.Flow.prototype.act;
O.onboarding.Flow.prototype.act=async function(id){if(id==='home'&&this.admin&&this.signedAsPerson&&!this.accountChosen&&!O.isTV)return act.call(this,id);if(id==='home'&&!this.nativeOffers){this.nativeOffers=true;const box=document.createElement('article');box.innerHTML='<h2>This screen</h2><p>Choose how Flight Day runs on this screen. You can do this later.</p>';for(const [label,method] of [['Make Flight Day this screen’s home','requestHome'],['Allow precise wake times','requestExactAlarm'],['Allow the launch alarm while idle','requestBattery']]){const b=document.createElement('button');b.dataset.focus='';b.textContent=label;b.onclick=()=>N[method]().catch(()=>{b.textContent='Open Android Settings to allow this';});box.append(b);}const later=document.createElement('button');later.dataset.focus='';later.textContent='Continue to Home';later.onclick=()=>act.call(this,'home');box.append(later);this.el.querySelector('.ob-page').replaceChildren(box);box.querySelector('button').focus();return;}return act.call(this,id);};
})();
