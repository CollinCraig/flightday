/* R2: strict frozen hub payloads, local visibility fallback, server-owned wake_set.
 * Only an explicit Set after a successful server dry run may dispatch dry_run:false. */
(function(){
 'use strict';
 const O=window.OW,S=O.space,doc=document,cache=new Map(),local=S.visibleFromHome;
 const STEP_OUT_MAX_MIN=15,VIEW_WAKE_LEAD=20,MINUTE=60000;
 const hubReady=()=>O.hub?.enabled()===true;
 const compass='N NNE NE ENE E ESE SE SSE S SSW SW WSW W WNW NW NNW'.split(' ');
 const fields='available id viewable net net_precision window_start window_end status km bearing_deg compass clear_sec clear_elevation_deg lighting boom travel travel_basis step_out_at visible_from source_stale reason plan plan_valid plan_reason sky'.split(' ');
 const geometry='net net_precision window_start window_end km bearing_deg compass clear_sec clear_elevation_deg lighting boom travel travel_basis step_out_at visible_from'.split(' ');
 const reasons=[null,'launch source stale','no home location','too far to see','time not firm','on hold'];
 const planReasons=[null,'launch time changed','launch source stale','forecast not out yet','not planned yet','not viewable'];
 const standby={'launch time changed':'Launch time changed — updating','launch source stale':'Launch time unconfirmed — data is stale','forecast not out yet':'Sky forecast not out yet'};
 const errors={alarm_off:'Launch alarms are off.',day_off:"That day's alarm is off.",already_ran:"That day's alarm has already run.",not_before_wake:"You'll be up by then. Choose a launch before your planned wake.",too_early:'This launch alarm is too early to set.',bad_date:'Choose a launch today or tomorrow.',busy:'Another wake change is running. Close and try again.',rate_limited:'Please wait ten seconds, then reopen to check the alarm.',unauthorized:'This screen is not allowed to set launch alarms.',unavailable:'Launch alarm controls are unavailable.',invalid_result:'The house could not confirm the requested date and time. Close and check again.',offline:'The house is offline. Reconnect and check again.',invalid_args:'The house could not validate this alarm. Close and check again.',too_soon:'Choose an alarm at least fifteen minutes from now.',override_other_date:'Another one-time wake is already set. Keep it or clear it first.',changed:'Launch or wake changed. Close and check again.'};
 const now=()=>O.nowMs(),stamp=v=>typeof v==='string'?Date.parse(v):NaN;
 const iso=v=>typeof v==='string'&&/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-]\d\d:\d\d)$/.test(v)&&Number.isFinite(stamp(v));
 const esc=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
 const text=(v,n)=>typeof v==='string'&&v.trim().length>0&&v.length<=n&&!/[\x00-\x1f\x7f]/.test(v);
 const keys=(v,names)=>!!v&&typeof v==='object'&&!Array.isArray(v)&&names.every(k=>Object.hasOwn(v,k));
 const states=()=>O.data?.provider?.states||{},client=()=>O.data?.client||O.data?.provider?.client;
 const setting=(key,id)=>O.data?.contract===3?client()?.setting?.(key):states()[id];
 const quiet=()=>!!(O.model?.isBedroom?.()||/bedroom/i.test(O.config.get('room')||''))&&(setting('sleep_mode','input_boolean.sleep_mode')?.state==='on'||O.data?.state?.launch?.sleeping===true);
 const date=at=>O.sleepSchedule.dateKey(at),time=at=>{const d=new Date(at);return String(d.getHours()).padStart(2,'0')+':'+String(d.getMinutes()).padStart(2,'0');};
 const clock=at=>O.sleepSchedule.clock(time(at));
 const clock12=at=>{const d=new Date(at),h=d.getHours();return (h%12||12)+':'+String(d.getMinutes()).padStart(2,'0')+' '+(h>=12?'PM':'AM');};
 const usable=v=>v?.available===true&&v.viewable===true&&v.source_stale===false;
 function planShape(p){return keys(p,['launch_id','net','headline','tip','confidence'])&&typeof p.launch_id==='string'&&iso(p.net)&&text(p.headline,90)&&text(p.tip,140)&&['low','medium','high'].includes(p.confidence)&&(p.accepted_at===undefined||iso(p.accepted_at));}
 function valid(v,l){
  if(!keys(v,fields)||v.id!==l.id||typeof v.available!=='boolean'||typeof v.source_stale!=='boolean'||typeof v.viewable!=='boolean'||typeof v.plan_valid!=='boolean'||!reasons.includes(v.reason)||!planReasons.includes(v.plan_reason))return false;
  if(v.plan_valid!==(v.plan_reason===null)||v.source_stale&&v.plan_reason!=='launch source stale'||!v.source_stale&&!v.viewable&&v.plan_reason!=='not viewable'||!v.source_stale&&v.viewable&&+l.net>now()+36*3600000&&v.plan_reason!=='forecast not out yet')return false;
  if(v.plan!==null&&!planShape(v.plan))return false;
  if(v.plan_valid){
   const p=v.plan,sky=v.sky;
   if(!usable(v)||!p||p.launch_id!==l.id||stamp(p.net)!==+l.net||!p.headline.includes(v.compass)||!p.headline.includes(clock12(v.step_out_at))||!keys(sky,['hour_local','cloud_pct','rain_pct','source','as_of'])||!text(sky.hour_local,30)||sky.source!=='Open-Meteo'||!iso(sky.as_of)||![sky.cloud_pct,sky.rain_pct].every(n=>typeof n==='number'&&Number.isFinite(n)&&n>=0&&n<=100)||v.plan_reason!==null)return false;
  }else if(v.sky!==null||v.plan!==null)return false;
  if(!v.available)return v.source_stale&&v.reason==='launch source stale'&&!v.viewable&&!v.plan_valid&&geometry.every(k=>v[k]===null)&&v.status===null;
  if(v.source_stale||!iso(v.net)||stamp(v.net)!==+l.net||typeof v.net_precision!=='string'||!iso(v.window_start)||!iso(v.window_end)||stamp(v.window_end)<stamp(v.window_start)||!text(v.status,60))return false;
  if(!v.viewable)return !v.plan_valid&&v.reason!==null&&geometry.slice(4).every(k=>v[k]===null);
  return !v.source_stale&&v.reason===null&&['SEC','MIN'].includes(v.net_precision)&&!['Hold','Scrub','Fail','TBD','Success','Partial Failure','In Flight'].includes(v.status)&&Number.isFinite(v.km)&&v.km>=2&&v.km<=(O.config.get('visible.km')||320)&&Number.isFinite(v.bearing_deg)&&v.bearing_deg>=0&&v.bearing_deg<360&&compass.includes(v.compass)&&Number.isFinite(v.clear_sec)&&v.clear_sec>=0&&v.clear_elevation_deg===5&&['day','twilight','night'].includes(v.lighting)&&typeof v.boom==='boolean'&&(v.travel===null||compass.includes(v.travel))&&typeof v.travel_basis==='string'&&iso(v.step_out_at)&&stamp(v.step_out_at)>=stamp(v.net)-STEP_OUT_MAX_MIN*MINUTE&&stamp(v.step_out_at)<=stamp(v.net)&&iso(v.visible_from)&&stamp(v.visible_from)===stamp(v.net)+v.clear_sec*1000&&stamp(v.step_out_at)>=stamp(v.window_start)-900000;
 }
 function current(l){const c=cache.get(l.id);return hubReady()&&c&&c.net===+l.net&&c.base===O.hub?.base()&&now()-c.at<90000&&valid(c.value,l)?c.value:null;}
 const plan=(v,l)=>usable(v)&&v.plan_valid&&v.plan?.launch_id===l.id?v.plan:null;
 let refreshing=null,sequence=0;const requests=new Map(),confirmReads=new Map();
 function invalidateViewing(id){
  cache.delete(id);
  if(dialog&&choice?.l.id===id){generation++;choice=null;pending=false;render(errors.changed);}
 }
 function invalidateAll(){for(const id of cache.keys())invalidateViewing(id);if(choice)invalidateViewing(choice.l.id);cache.clear();}
 async function fetchViewing(l,forConfirm=false){
  if(!hubReady()){invalidateViewing(l.id);return null;}
  if(!forConfirm&&confirmReads.has(l.id))return null;
  const seq=sequence,base=O.hub.base(),request=(requests.get(l.id)||0)+1;requests.set(l.id,request);if(forConfirm)confirmReads.set(l.id,request);
  try{
   const r=await O.hub.get('/v1/launches/'+encodeURIComponent(l.id)+'/viewing',4000);
   if(seq!==sequence||base!==O.hub.base()||!hubReady()||requests.get(l.id)!==request)return null;
   if(r.ok&&valid(r.data,l)){cache.set(l.id,{value:r.data,net:+l.net,at:now(),base});return r.data;}
  }catch{/* Missing/offline viewing never authorizes a cached confirmation. */}
  finally{if(confirmReads.get(l.id)===request)confirmReads.delete(l.id);}
  if(seq===sequence&&requests.get(l.id)===request)invalidateViewing(l.id);return null;
 }
 function refresh(){
  if(!hubReady()){sequence++;invalidateAll();S.emit('viewing');return Promise.resolve();}if(refreshing)return refreshing;
  const list=[...(S.launches||[])].filter(l=>l.net>now()-3600000).sort((a,b)=>a.net-b.net).slice(0,2);
  for(const l of [S.focus,O.views?.selectedLaunch?.()])if(l&&!list.some(x=>x.id===l.id))list.push(l);
  refreshing=Promise.resolve().then(async()=>{try{for(const l of list)await fetchViewing(l);}finally{refreshing=null;S.emit('viewing');}});return refreshing;
 }

 S.visibleFromHome=function(l){if(quiet())return null;const v=current(l);if(v?.available&&!v.source_stale&&!v.viewable)return null;if(!usable(v))return local.call(S,l);return {km:v.km,bearing:v.bearing_deg,compass:v.compass,clearSec:v.clear_sec,twilight:v.lighting==='twilight',night:v.lighting==='night',boom:v.boom};};
 function capable(){
  const c=client();if(!O.data?.status?.connected||!c?.ready||c.readOnly||typeof c.ask!=='function')return false;
  if(O.data.contract===2)return O.config.get('ha.paired')!==true&&c.info?.principal!=='screen'&&Array.isArray(states()['sensor.flightday_wake_controls']?.attributes?.features)&&states()['sensor.flightday_wake_controls'].attributes.features.includes('launch_set');
  return O.data.contract===3&&Array.isArray(c.info?.capabilities?.wake)&&c.info.capabilities.wake.includes('launch_set')&&(['admin','user'].includes(c.info?.principal)||c.info?.principal==='screen'&&O.model.screen()?.alarm===true);
 }
 function eligibility(l,v=current(l)){
  if(quiet()||!hubReady()||!usable(v)||!capable()||stamp(v.step_out_at)<+l.net-STEP_OUT_MAX_MIN*MINUTE||stamp(v.step_out_at)>+l.net)return null;
  const value=(key,id)=>setting(key,id)?.state,net=new Date(l.net),step=new Date(v.step_out_at),tomorrow=new Date(now());tomorrow.setDate(tomorrow.getDate()+1);
  const day=net.toLocaleDateString('en-US',{weekday:'long'}),key=day.toLowerCase(),d=date(net),weekly=O.sleepSchedule.time(value('wake_'+key,'input_datetime.launch_time_'+key));
  const alarmId=O.data.contract===3?client()?.launch?.alarm_id:value('alarm_id','input_text.launch_alarm_id');
  const rawOverride=value('wake_override','input_datetime.launch_override'),overrideAt=typeof rawOverride==='string'?Date.parse(rawOverride.replace(' ','T')):NaN;
  if(![date(now()),date(tomorrow)].includes(d)||date(step)!==d||!weekly||typeof alarmId!=='string'||['unknown','unavailable'].includes(alarmId)||!Number.isFinite(overrideAt))return null;
  const overrideDate=date(overrideAt),hasOverride=overrideDate!=='2000-01-01';
  // The single dated helper must not displace another pending one-time wake.
  if(hasOverride&&overrideDate!==d&&overrideAt>now()&&alarmId.slice(0,10)!==overrideDate)return null;
  const wake=hasOverride&&overrideDate===d?time(overrideAt):weekly,[h,m]=wake.split(':').map(Number),wakeAt=new Date(net);wakeAt.setHours(h,m,0,0);
  const at=Math.floor((+step-VIEW_WAKE_LEAD*MINUTE)/MINUTE)*MINUTE,alarm=new Date(at);
  const earliest=Math.floor((+net-(VIEW_WAKE_LEAD+STEP_OUT_MAX_MIN)*MINUTE)/MINUTE)*MINUTE,latest=Math.floor((+net-VIEW_WAKE_LEAD*MINUTE)/MINUTE)*MINUTE;
  if(at<earliest||at>latest||date(at)!==d||alarm.getHours()*60+alarm.getMinutes()<180||at<now()+15*60000||alarmId.slice(0,10)===d)return null;
  if(value('alarm_enabled','input_boolean.launch_alarm_enabled')!=='on'||value('alarm_'+key,'input_boolean.launch_alarm_'+key)!=='on')return {copy:day+"'s alarm is off"};
  if(+step>+wakeAt-15*60000)return {copy:step.getHours()<18?"You'll be up by then":''};
  return {at,date:d,time:time(at),day,wake,weekly};
 }

 function html(l){
  if(quiet())return '';const v=current(l);if(!v||v.plan_reason==='not viewable')return '';const p=plan(v,l),a=eligibility(l,v);let body='';
  if(p)body='<b>'+esc(p.headline)+'</b><p>'+esc(p.tip)+'</p><p class="viewing-sky">Sky at '+esc(v.sky.hour_local)+': '+v.sky.cloud_pct+'% cloud · Open-Meteo</p><small>AI viewing tip · checked against launch data</small>';
  else body=esc(standby[v.plan_reason]||'');
  if(a?.at)body+='<button class="btn" data-focus data-fid="launch-alarm-'+esc(l.id)+'" data-launch-alarm="'+esc(l.id)+'">Set launch alarm · Wake me at '+esc(clock(a.at))+'</button>';else if(a?.copy)body+='<p>'+esc(a.copy)+'</p>';
  return body?'<div class="launch-view" aria-label="Launch viewing plan">'+body+'</div>':'';
 }
 function briefing(){if(quiet())return '';return (S.launches||[]).filter(l=>date(l.net)===date(now())&&l.net>now()).slice().sort((a,b)=>a.net-b.net).map(l=>{const p=plan(current(l),l);return p?'<p class="brief-launch">Launch: '+esc(p.headline)+'</p>':'';}).filter(Boolean).slice(0,2).join('');}
 let dialog=null,choice=null,pending=false,restore=null,generation=0,dispatching=false;
 const session=()=>({client:client(),epoch:client()?.epoch,provider:O.data?.provider,contract:O.data?.contract});
 const sameSession=s=>s.client===client()&&s.epoch===client()?.epoch&&s.provider===O.data?.provider&&s.contract===O.data?.contract;
 const override=()=>setting('wake_override','input_datetime.launch_override')?.state??null;
 function native(name){if(!dialog)return false;if(['back','home'].includes(name))close();return true;}
 function close(){generation++;dialog?.remove();dialog=null;choice=null;pending=false;if(restore?.isConnected)restore.focus();else [...doc.querySelectorAll('[data-fid]')].find(b=>b.dataset.fid===restore?.dataset?.fid)?.focus();}
 function render(message,canSet=false){
  if(!dialog)return;dialog.innerHTML='<div><h2 id="launchAlarmTitle">Set launch alarm</h2><p role="status" aria-live="polite">'+esc(message)+'</p>'+(canSet?'<button class="btn" data-focus data-launch-confirm>Set alarm</button>':'')+'<button class="btn" data-focus data-launch-close>Cancel</button></div>';dialog.querySelector('[data-launch-close]').focus();
 }
 const wireTime=v=>typeof v==='string'&&/^([01]\d|2[0-3]):[0-5]\d$/.test(v);
 function alarmAt(r,a){
  // Prefer the server's offset ISO; legacy clock-only replies use the requested date.
  return iso(r?.alarm_at)?stamp(r.alarm_at):wireTime(r?.alarm_at)?Date.parse(a.date+'T'+r.alarm_at+':00'):NaN;
 }
 function resultValid(r,a){const at=alarmAt(r,a);return !!r&&r.ok===true&&r.date===a.date&&Number.isFinite(at)&&date(at)===a.date&&time(at)===a.time&&at===a.at&&(r.replaces===null||wireTime(r.replaces));}
 function refusal(r){
  // Drop the reason fallback next release. A present code always takes precedence.
  return r&&Object.hasOwn(r,'code')?r.code:r?.reason;
 }

 function declined(r){return {code:refusal(r),serverCopy:typeof r.message==='string'?r.message.replace(/[\x00-\x1f\x7f]/g,' ').trim().slice(0,200):''};}
 async function request(a,dry_run){
  if(!capable()||quiet())throw {code:'unavailable'};if(dispatching)throw {code:'busy'};
  const c=client(),data={date:a.date,time:a.time,dry_run};dispatching=true;
  try{
   if(O.data.contract===2){const wire=await c.ask({type:'call_service',domain:'script',service:'flightday_wake_set_launch',service_data:data,return_response:true});return wire?.response;}
   // The pinned client's convenience allow-list predates wake_set; preserve it.
   // Apply its current write guard to this explicitly advertised server action.
   c.requireWrite();return await c.ask({type:'flightday/action',action:'wake_set',data});
  }finally{dispatching=false;}
 }

 function replacement(r,a){const at=clock(alarmAt(r,a));return r.replaces?'Your '+O.sleepSchedule.clock(r.replaces)+' wake is replaced by '+at+'.':'Your usual '+a.day+' '+O.sleepSchedule.clock(a.weekly)+' alarm is replaced by '+at+'.';}
 async function open(id){
  if(dialog)return;const l=(S.launches||[]).find(l=>l.id===id),a=l&&eligibility(l);if(!a?.at)return;
  restore=doc.activeElement;const ticket=++generation;choice={l,a,net:l.net,session:session(),hubBase:O.hub.base(),override:override(),preview:null};dialog=doc.createElement('div');dialog.className='launch-alarm-dialog';dialog.setAttribute('role','dialog');dialog.setAttribute('aria-modal','true');dialog.setAttribute('aria-labelledby','launchAlarmTitle');doc.body.append(dialog);pending=true;render('Checking the launch alarm with the house…');
  try{const r=await request(a,true);if(ticket!==generation)return;if(!hubReady()||O.hub.base()!==choice.hubBase||!usable(current(l))||!sameSession(choice.session)||!capable()||quiet())throw {reason:'changed'};if(r?.ok===false)throw declined(r);if(!resultValid(r,a))throw {code:'invalid_result'};choice.preview=r;pending=false;
   render(r.replaces?'Replace your '+O.sleepSchedule.clock(r.replaces)+' wake on '+a.day+'? Wake me at '+clock(alarmAt(r,a))+' for the launch.':'Wake me at '+clock(alarmAt(r,a))+' '+a.day+' for the launch? '+replacement(r,a),true);
  }catch(e){if(ticket!==generation)return;pending=false;choice=null;render(e?.serverCopy||errors[refusal(e)]||'The house could not check this alarm. Close and try again.');}
 }
 async function confirm(){
  if(!dialog||pending||!choice?.preview)return;const ticket=generation,saved=choice;pending=true;render('Setting the launch alarm…');
  try{const viewing=await fetchViewing(saved.l,true);if(ticket!==generation)return;const next=viewing&&eligibility(saved.l,viewing);if(!hubReady()||O.hub.base()!==saved.hubBase||!sameSession(saved.session)||saved.l.net!==saved.net||next?.at!==saved.a.at||override()!==saved.override)throw {reason:'changed'};
   // Invalidate the confirmation before dispatch: double taps never send a second set.
   choice=null;const r=await request(saved.a,false);if(ticket!==generation)return;if(r?.ok===false)throw declined(r);if(!resultValid(r,saved.a))throw {code:'invalid_result'};
   render('Launch alarm set for '+clock(alarmAt(r,saved.a))+' '+saved.a.day+'. '+replacement(r,saved.a));dialog.querySelector('[data-launch-close]').textContent='Done';
  }catch(e){if(ticket!==generation)return;choice=null;render(e?.serverCopy||errors[refusal(e)]||'Alarm change not confirmed. Close and check again.');}
  finally{if(ticket===generation)pending=false;}
 }
 doc.addEventListener('click',e=>{const b=e.target.closest?.('[data-launch-alarm],[data-launch-confirm],[data-launch-close]');if(!b)return;e.preventDefault();e.stopImmediatePropagation();if(b.hasAttribute('data-launch-alarm'))open(b.dataset.launchAlarm);else if(b.hasAttribute('data-launch-confirm'))confirm();else close();},true);
 doc.addEventListener('keydown',e=>{if(!dialog)return;e.preventDefault();e.stopImmediatePropagation();if(e.repeat)return;if(['Escape','BrowserBack','Backspace','Home'].includes(e.key))return close();if(pending){if(['Enter',' '].includes(e.key)&&doc.activeElement?.hasAttribute('data-launch-close'))close();return;}const buttons=[...dialog.querySelectorAll('button:not(:disabled)')],i=buttons.indexOf(doc.activeElement);if(e.key.startsWith('Arrow')||e.key==='Tab')buttons[(i+(['ArrowLeft','ArrowUp'].includes(e.key)||e.shiftKey?-1:1)+buttons.length)%buttons.length]?.focus();if(['Enter',' '].includes(e.key))doc.activeElement?.click();},true);
 doc.addEventListener('keyup',e=>{if(dialog){e.preventDefault();e.stopImmediatePropagation();}},true);
 S.on(topic=>{if(topic==='launches')refresh();});
 O.hub?.on(topic=>{if(['viewing_plan','up'].includes(topic))refresh();if(topic==='down'){sequence++;invalidateAll();S.emit('viewing');}});
 O.config.on(path=>{if(path==='wallhub.url'){sequence++;invalidateAll();refresh();}});
 O.data?.on(()=>{if(dialog&&(quiet()||!capable()||choice&&!sameSession(choice.session)))close();});
 setInterval(()=>{refresh();S.emit('viewing');},60000);
 function home(){const l=(S.launches||[]).filter(l=>current(l)&&current(l).plan_reason!=='not viewable'&&l.net>now()&&S.visibleFromHome(l)).sort((a,b)=>a.net-b.net)[0];if(!l||quiet())return '';const v=S.visibleFromHome(l);return '<div class="launch-view-home"><b>'+esc((l.rocket||'Launch')+' · '+(l.mission||''))+'</b><p>Visible from home: look '+esc(v.compass)+', about '+v.clearSec+' s after liftoff</p>'+html(l)+'</div>';}

 O.launchView={native,home,refresh,valid,current,html,briefing,eligibility,quiet,capable,open,confirm,close};
})();
