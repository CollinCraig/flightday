/* Wake changes belong to HA. House v2 uses its house token; v3 uses authorized Flight Day actions.
 * Adapter: request(kind: "delay" | "cancel", args) -> Promise<WakeResult>.
 * It must return the script response, never an optimistic acknowledgement. */
(function(){
 'use strict';
 const O=window.OW, doc=document;
 const errors={invalid_args:'Choose a valid later time.',no_wake:'There is no armed wake to change.',too_soon:'Choose a time farther from now.',too_far:'Choose an earlier time.',after_up_by:'This is after your up-by time.',busy:'Another wake change is running. Try again.',unauthorized:'This screen is not allowed to change wakes.',rate_limited:'Please wait ten seconds before another wake change.',unavailable:'Wake changes are not connected yet.',offline:'The house is offline. Try again when connected.'};
 let adapter=null, dialog=null, restore=null, pending=false, generation=0, choice=null, phase='choose', result=null, message='', picked='';
 const paired=()=>O.data?.client?.info?.principal==='screen'||O.data?.provider?.client?.info?.principal==='screen'||O.config.get('ha.paired')===true;
 const houseV2=()=>O.data?.contract===2&&!paired()&&!O.demo?.active;
 const client=()=>O.data?.client||O.data?.provider?.client;
 const v3=()=>O.data?.contract===3;
 let unauthorizedSession=null,rateUntil=0,rateTimer=null;
 const denied=()=>!!unauthorizedSession&&unauthorizedSession.client===client()&&unauthorizedSession.epoch===client()?.epoch;
 const available=()=>v3()?(denied()?false:(['admin','user'].includes(client()?.info?.principal)||client()?.info?.principal==='screen'&&O.model.screen()?.alarm===true)):!paired()&&(!!adapter||houseV2());
 let lastSend=-Infinity,queue=Promise.resolve();
 function limited(fn,preview=false){const task=queue.catch(()=>{}).then(async()=>{const wait=preview?0:Math.max(0,10000-(Date.now()-lastSend));if(wait)await new Promise(r=>setTimeout(r,wait));if(!preview)lastSend=Date.now();return fn();});queue=task.catch(()=>{});return task;}
 const screenLabel=()=>String(O.model.screen()?.name||(O.mode==='panel'?'Wall panel':O.isTV?'TV':'Desktop')).replace(/[\x00-\x1f\x7f]/g,'').trim().slice(0,40)||'Screen';
 const houseAdapter={request(kind,args){if(!houseV2())return Promise.reject({code:'policy_denied'});return limited(()=>houseRequest(kind,args),args.dry_run===true);}};
 async function houseRequest(kind,args){
  // Resolve the current session for EVERY request, including Confirm after reconnect.
  if(!houseV2())throw {code:'policy_denied'};
  const client=O.data.client||O.data.provider?.client;
  if(!client?.ready||!O.data.status.connected)throw {code:'offline'};
  if(!['delay','cancel'].includes(kind))throw {code:'invalid_args'};
  const fields=kind==='cancel'?['scope','dry_run']:['minutes','at','force','dry_run'];
  const data=Object.fromEntries(fields.filter(k=>args[k]!==undefined).map(k=>[k,args[k]]));
  data.by=screenLabel();if(kind==='cancel')data.scope='today';
  const wire=await client.ask({type:'call_service',domain:'script',service:'flightday_wake_'+kind,service_data:data,return_response:true});
  return wire?.response; // HA WebSocket envelope. A bare acknowledgement is not success.
 }
 const screenAdapter={request(kind,args){if(!v3()||!available())return Promise.reject({code:'policy_denied'});return limited(async()=>{if(!v3()||!available())throw {code:'policy_denied'};const fields=kind==='cancel'?['scope','dry_run']:['minutes','at','force','dry_run'];const data=Object.fromEntries(fields.filter(k=>args[k]!==undefined).map(k=>[k,args[k]]));if(kind==='cancel')data.scope='today';return client().action(kind==='cancel'?'wake_cancel':'wake_delay',data);},args.dry_run===true);}};
 const esc=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
 const clock=at=>O.time.text(new Date(at));
 const night=()=>O.isDream||(O.goodnight?.night()??(O.model.isBedroom()&&!!(O.app?.night||O.data?.state?.launch?.sleeping)));
 function next(){
  if(v3()){const n=client()?.launch?.next_wake;return n&&Number.isFinite(Date.parse(n.at))?n:null;}
  const raw=O.data?.provider?.states?.['sensor.flightday_next_wake'] || O.data?.state?.nextWake;
  if(!raw||!Number.isFinite(Date.parse(raw.state)))return null;
  return {at:raw.state,...raw.attributes};
 }
 const line=()=>O.goodnight?.nextLine(next())||'Next wake · Unavailable';
 function homeLine(){if(!available())return '';return '<button class="btn wake-delay-home" data-focus data-fid="wake-next" data-act="wake.delay.open">'+esc(line())+'</button>';}
 function button(id,label,disabled=false){return '<button class="btn" '+(disabled?'disabled ':'')+'data-focus data-fid="wd-'+id+'" data-wake-delay="'+id+'">'+esc(label)+'</button>';}
 function bounds(){const n=next();if(!n)return null;if(v3()){const d=n.delay;return d&&Number.isFinite(Date.parse(d.earliest))&&Number.isFinite(Date.parse(d.latest))?{earliest:Date.parse(d.earliest),latest:Date.parse(d.latest),up_by:d.up_by}:null;}const end=new Date(n.at);end.setHours(23,59,59,999);return {earliest:Date.now()+660000,latest:Math.min(Date.now()+43200000,+end),up_by:n.up_by};}
 function pickedAt(value=picked){const n=next();if(!n||!value)return NaN;const d=new Date(n.at),[h,m]=value.split(':').map(Number);d.setHours(h,m,0,0);return +d;}
 function pickerError(){const b=bounds(),at=pickedAt();if(!Number.isFinite(at))return 'Wake times are unavailable.';if(!b)return v3()?'Wake times are unavailable.':null;if(at<b.earliest)return errors.too_soon;if(at>b.latest)return errors.too_far;return null;}
 function render(){
  if(!dialog)return;
  dialog.classList.toggle('night',night());
  let controls='';
  if(phase==='choose')controls=button('keep',next()?'Keep '+clock(next().at):'Keep current wake')+button('15','+15')+button('30','+30')+button('60','+60')+button('pick','Pick a time',!next())+button('cancel',"Cancel today's wake");
  if(phase==='pick')controls='<p>'+esc(O.time.text(picked))+'</p>'+(bounds()?'<p>From '+esc(clock(bounds().earliest))+' to '+esc(clock(bounds().latest))+(bounds().up_by?' · Up by '+esc(clock(bounds().up_by)):'')+'</p>':'')+button('hour-down','Hour −')+button('hour-up','Hour +')+button('minute-down','Minute −')+button('minute-up','Minute +')+button('time','Check this time',!!pickerError());
  if(phase==='confirm')controls=button('confirm',choice.kind==='cancel'?'Confirm cancel today':'Confirm');
  if(phase==='force')controls=button('force','Move anyway');
  dialog.innerHTML='<div class="wake-delay-card"><h2 id="wakeDelayTitle">Delay wake</h2><p role="status" aria-live="polite">'+esc(pending?'Checking with the house…':message||'Choose how much longer to sleep.')+'</p><div class="wake-delay-actions">'+controls+button('close',['done','denied'].includes(phase)?'Done':'Back')+'</div></div>';
  dialog.querySelectorAll('button').forEach(b=>b.disabled=b.disabled||pending||(Date.now()<rateUntil&&!['close','keep'].includes(b.dataset.wakeDelay)));
  dialog.querySelector('button:not(:disabled)')?.focus();
 }
 function close(){if(pending)return;generation++;dialog?.remove();dialog=null;restore?.focus();}
 function open(){
  if(dialog||!available())return;restore=doc.activeElement;generation++;phase='choose';message='';result=null;choice=null;
  const n=next();picked=n?new Date(n.at).getHours().toString().padStart(2,'0')+':'+new Date(n.at).getMinutes().toString().padStart(2,'0'):'';
  dialog=doc.createElement('div');dialog.className='wake-delay'+(night()?' night':'');dialog.setAttribute('role','dialog');dialog.setAttribute('aria-modal','true');dialog.setAttribute('aria-labelledby','wakeDelayTitle');doc.body.append(dialog);render();
 }
 function rejected(code,resume){
  message=errors[code]||'The house could not confirm the change. Try again.';
  if(code==='unauthorized'&&v3()){
   unauthorizedSession={client:client(),epoch:client()?.epoch};phase='denied';
   doc.querySelectorAll('[data-act="wake.delay.open"]').forEach(el=>el.hidden=true);return;
  }
  if(code==='rate_limited'){
   phase=resume;rateUntil=Date.now()+10000;clearTimeout(rateTimer);
   rateTimer=setTimeout(()=>{rateUntil=0;if(dialog){message=phase==='confirm'?(choice.kind==='cancel'?"Cancel today's wake?":'Delay to '+clock(choice.args.at)+'?'):phase==='force'?errors.after_up_by:'';render();}},10000);return;
  }
  phase=code==='after_up_by'&&choice.kind==='delay'?'force':'choose';
 }
 async function request(dry,force=false){
  if(pending)return;
  const ticket=generation,resume=phase;pending=true;render();
  try{
   if(!available())throw {code:'unavailable'};
   const transport=adapter||(v3()?screenAdapter:houseAdapter);
   let response;
   const args={...choice.args,by:O.app?.deviceId?.()||'web',dry_run:dry,...(force?{force:true}:{})};
   for(let attempt=0;attempt<2;attempt++){try{response=await transport.request(choice.kind,args);}catch(e){response={ok:false,code:e.code};}if(response?.code!=='busy')break;}
   if(ticket!==generation)return;
   result=response;
   if(!response||typeof response.ok!=='boolean')throw {code:'unavailable'};
   if(!response.ok){
    rejected(response.code,resume);return;
   }
   if(choice.kind==='delay'&&!Number.isFinite(Date.parse(response.wake_at)))throw {code:'unavailable'};
   if(dry){phase='confirm';message=choice.kind==='cancel'?"Cancel today's wake?":'Delay to '+clock(response.wake_at)+'?';choice.force=force;if(choice.kind==='delay')choice.args={at:response.wake_at};}
   else{phase='done';message=choice.kind==='cancel'?"Today's wake cancelled":'Wake delayed to '+clock(response.wake_at);}
   if(response.warnings?.some(w=>['comfort_not_restored','comfort_not_applied'].includes(w)))message+=' · Comfort could not be restored.';
  }catch(e){rejected(e.code,resume);}
  finally{pending=false;if(ticket===generation)render();}
 }
 function act(id){
  if(pending)return;
  if(id==='close'||id==='keep')return close();
  if(Date.now()<rateUntil||phase==='denied')return;
  if(id==='time'&&pickerError()){message=pickerError();return render();}
  if(['15','30','60','cancel','time'].includes(id)){choice={kind:id==='cancel'?'cancel':'delay',args:id==='cancel'?{scope:'today'}:id==='time'?{at:picked}:{minutes:+id}};return request(true);}
  if(id==='confirm')return request(false,!!choice.force);
  // Force is first validated with a dry run; a separate Confirm commits it.
  if(id==='force')return request(true,true);
  if(id==='pick'){if(!next())return;phase='pick';message='Choose a later time.';return render();}
  if(/^(hour|minute)-(up|down)$/.test(id)){let [h,m]=picked.split(':').map(Number);let total=Math.max(0,Math.min(1439,h*60+m+(id.startsWith('hour')?60:1)*(id.endsWith('up')?1:-1)));const b=bounds();if(b){const d=new Date(next().at);d.setHours(Math.floor(total/60),total%60,0,0);const clamped=new Date(Math.max(b.earliest,Math.min(b.latest,+d)));total=clamped.getHours()*60+clamped.getMinutes();}picked=String(Math.floor(total/60)).padStart(2,'0')+':'+String(total%60).padStart(2,'0');render();dialog.querySelector('[data-wake-delay="'+id+'"]')?.focus();}
 }
 doc.addEventListener('click',e=>{const b=e.target.closest?.('[data-wake-delay],[data-act="wake.delay.open"]');if(!b)return;e.preventDefault();e.stopImmediatePropagation();if(b.dataset.act)open();else act(b.dataset.wakeDelay);},true);
 doc.addEventListener('pointerdown',e=>{if(dialog||e.target.closest?.('[data-act="wake.delay.open"]')){if(dialog)e.stopImmediatePropagation();}},true);
 doc.addEventListener('keydown',e=>{
  if(!dialog)return;if(['AudioVolumeUp','AudioVolumeDown','AudioVolumeMute'].includes(e.key))return;
  e.preventDefault();e.stopImmediatePropagation();if(e.repeat||pending)return;
  if(['Escape','Backspace','BrowserBack','Home','BrowserHome'].includes(e.key))return close();
  const buttons=[...dialog.querySelectorAll('button:not(:disabled)')],i=buttons.indexOf(doc.activeElement);
  if(e.key.startsWith('Arrow')||e.key==='Tab'){const delta=['ArrowLeft','ArrowUp'].includes(e.key)||e.shiftKey?-1:1;buttons[Math.max(0,Math.min(buttons.length-1,i+delta))]?.focus();}
  if(e.key==='Enter'||e.key===' ')act(doc.activeElement?.dataset.wakeDelay);
 },true);
 doc.addEventListener('keyup',e=>{if(dialog){e.preventDefault();e.stopImmediatePropagation();}},true);
 O.data.on((topic,event)=>{if(topic==='model'&&O.model.screen()?.alarm===false)unauthorizedSession=null;if(['model','all','client'].includes(topic)||topic==='wall-event'&&['wake_delayed','wake_cancelled'].includes(event?.action)){doc.querySelectorAll('[data-fid="wake-next"]').forEach(el=>{el.textContent=line();});}
const allowed=available();doc.querySelectorAll('[data-act="wake.delay.open"]').forEach(el=>el.hidden=!allowed);if(!allowed&&dialog){generation++;dialog.remove();dialog=null;pending=false;}});
 O.wakeDelay={open,homeLine,next,bounds,available,notice(at){if(!Number.isFinite(Date.parse(at)))return;if(!dialog)open();if(dialog){phase='done';message='Wake delayed to '+clock(at);render();}},houseAdapter,screenAdapter,native(name){if(!dialog||!['back','home','menu','play-pause','fast-forward'].includes(name))return false;if(name==='back'||name==='home')close();return true;},install(a){if(!a||typeof a.request!=='function')throw Error('Wake adapter requires request');adapter={request:(...args)=>limited(()=>a.request(...args),args[1]?.dry_run===true)};},fake(responses){const calls=[];return {calls,async request(kind,args){calls.push({kind,args:{...args}});return responses.shift()||{ok:false,code:'no_wake'};}};}};
})();
