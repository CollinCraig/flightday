/* Goodnight form: drafts are local; only the primary button commits the dated plan.
 * House effects belong to HA. This module never calls a native service or audio API. */
(function(){
 'use strict';
 const O=window.OW,D=document;
 const copy=Object.freeze({title:'Goodnight',close:'Close',wake:'Wake',next:'Next wake',off:'Off',on:'On',unavailable:'Unavailable',changed:'changed for this day only',choose:'Choose a wake time',sleepIn:'No alarm · sleep in',alarm:'Alarm',sound:'Sleep sound',lights:'Lights and TVs off',whole:'Whole house',bedroom:'Bedroom only',more:'More options',fewer:'Fewer options',wakeNow:'Wake up now',delay:'Delay wake',cancel:"Cancel today's wake",offline:'House not connected · only this screen goes dark',refused:'The house did not confirm. Only this screen is in night mode.',weekly:'Use weekly plan',event:'Before your first event',weekday:'Weekday',weekend:'Weekend',who:"Who's waking",upBy:'Up by',notSet:'Not set',schedule:'Weekly schedule',bedtime:'Bedtime target',volume:'Volume',unmute:'Speaker muted · Unmute',house:'House',thermostat:'Thermostat',comfort:'Comfort schedule',screen:'This screen',when:'When woken at night',black:'Pure black',clock:'Night clock',try:'Try it',tryNight:'Try night screen',tryAlarm:'Try the alarm',settings:'Alarm settings',deviceSound:'Plays on this device when Flight Day is open',selection:'Sound',today:'Today',tomorrow:'Tomorrow',apply:'Apply',back:'Back'});
 const esc=s=>O.esc(String(s??'')),pad=n=>String(n).padStart(2,'0'),hm=at=>{const d=new Date(at);return pad(d.getHours())+':'+pad(d.getMinutes());};
 const model=()=>O.views.sleepModel(),valid=at=>at!=null&&Number.isFinite(+new Date(at)),key=at=>['sunday','monday','tuesday','wednesday','thursday','friday','saturday'][new Date(at).getDay()];
 let draft=null,modal=null,restore=null,opening=0,committing=false,child=null;
 function resolve(){
  const M=model(),n=O.wakeDelay?.next(),S=O.data.state.sleepSchedule;
  if(n&&valid(n.at))return {...n,at:+new Date(n.at)};
  // Only real house schedule data is a fallback. sleepModel's offline configuration defaults are not a plan.
  if(M.local||M.localCore)return null;
  const override=S?.overrideAt;
  if(valid(override)&&override>O.nowMs())return {at:+override,armed:true,source:'override'};
  for(let off=0;off<8;off++){
   const at=new Date(O.nowMs());at.setDate(at.getDate()+off);
   const row=M.days?.find(d=>d.key===key(at)&&d.on===true&&O.sleepSchedule.time(d.time));
   if(!row)continue;const [h,m]=row.time.split(':').map(Number);at.setHours(h,m,0,0);
   if(+at>O.nowMs())return {at:+at,armed:!!M.master,source:'weekly'};
  }
  return null;
 }
 function nextLine(n=resolve()){
  if(!n)return copy.next+' · '+copy.unavailable;
  if(n.armed===false)return copy.next+' · '+copy.off;
  return copy.next+' · '+new Date(n.at).toLocaleDateString('en-US',{weekday:'short'})+' '+O.time.text(new Date(n.at))+(isChanged(n)?' · '+copy.changed:'');
 }
 function isChanged(n){return ['override','delayed','delay','one_time','one-time'].includes(n?.source)||n?.override===true;}
 function seed(){
  const M=model(),n=resolve(),row=n&&M.days?.find(d=>d.key===key(n.at));
  const sounds=(M.sounds||[]).filter(s=>!/^off$/i.test(s));
  const last=O.store.get('goodnight.sound.last'),sound=M.sound&&!/^off$/i.test(M.sound)?M.sound:sounds.includes(last)?last:sounds[0]||null;
  if(sound)O.store.set('goodnight.sound.last',sound);
  return {at:n?.at??null,initial:n?.at??null,source:n?.source,alarm:!!(n&&(row?.on===true||isChanged(n))),sound,soundOn:!!M.sound&&!/^off$/i.test(M.sound),initialSound:M.sound||'Off',scope:'house',more:false,clear:false,picker:false,picked:'',error:'',busy:false};
 }
 const asleep=()=>!!(model().sleeping||O.app?.night&&!O.app.night.preview);
 const night=()=>asleep()||O.model.isBedroom()&&(O.app?.night||O.now().getHours()>=20||O.now().getHours()<4);
 function ensure(){return draft||(draft=seed());}
 function button(id,label,disabled=false,cls=''){return '<button type="button" class="gn-control '+cls+'" data-focus data-fid="gn-'+id+'" data-gn="'+id+'"'+(disabled?' disabled':'')+(id===(asleep()?'close':'go')?' data-focus-first':'')+(id==='earlier'?' aria-label="15 minutes earlier"':id==='later'?' aria-label="15 minutes later"':'')+'>'+label+'</button>';}
 function row(id,label,value,disabled=false){return button(id,'<span>'+esc(label)+'</span><b>'+esc(value)+'</b>',disabled,'gn-row');}
 function offLabel(){
  const off=O.roles.get('goodnight_off');
  if(O.data.contract===3){const ids=Array.isArray(off)?off:[],r=O.model.config?.roles||{};const lights=ids.some(id=>/^(light|switch)\./.test(id))||off?.lights==='all'||off?.switches?.length;const tvs=off?.media==='all'||r.tvs?.some(tv=>ids.includes(tv.media_player));return lights&&tvs?copy.lights:lights?'Lights off':tvs?'TVs off':'';}
  return O.data.has('lights')?copy.lights:'';
 }
 function group(title,content){return '<section class="gn-group"><h3>'+esc(title)+'</h3>'+content+'</section>';}
 function moreHtml(s){
  const M=model(),row=M.days?.find(d=>d.key===key(s.at))||{},S=O.data.state.sleepSchedule;
  const scheduled=row.time,weekly=M.days||[],suggest=O.views.suggestWake?.(),label=O.smartComfort?.goodnightLabel();
  const quick=(days)=>weekly.find(d=>days.includes(d.key)&&O.sleepSchedule.time(d.time))?.time;
  const wd=quick(['monday','tuesday','wednesday','thursday','friday']),we=quick(['saturday','sunday']);
  const bedtime=S?.days?.find(d=>d.key===key(s.at))?.bedtime||row.bedtime;
  return group(copy.wake,
   rowButton('weekly',copy.weekly,scheduled?O.time.text(scheduled):copy.unavailable,!(s.at!==s.initial||isChanged(s)||isChanged(resolve())))+
   (suggest?.time?rowButton('event',copy.event,O.time.text(suggest.time)+' · '+(suggest.event?.title||'')): '<p data-fid="gn-event-unavailable">'+copy.event+' · '+copy.unavailable+'</p>')+
   rowButton('weekday',copy.weekday,wd?O.time.text(wd):copy.unavailable,!wd)+rowButton('weekend',copy.weekend,we?O.time.text(we):copy.unavailable,!we)+
   rowButton('who',copy.who,(O.wake?.crewName(row.crew)||'—')+(row.name?' · Every '+row.name:''),!row.key)+
   '<div class="gn-adjust"><span>'+copy.upBy+' · '+(row.upBy&&row.upBy!=='00:00'?esc(O.time.text(row.upBy)):copy.notSet)+'</span>'+button('upby-down','−',!row.key)+button('upby-up','+',!row.key)+'</div>'+
   rowButton('delay',copy.delay,'',!O.wakeDelay?.available())+rowButton('schedule',copy.schedule,bedtime?copy.bedtime+' '+O.time.text(bedtime):'',false))+
   group(copy.sound,(M.sounds||[]).filter(x=>!/^off$/i.test(x)).map((x,i)=>rowButton('sound-'+i,copy.selection,x)).join('')+
    '<div class="gn-adjust" data-fid="gn-volume"><span>'+copy.volume+' · '+(M.volume!=null?M.volume+'%':copy.unavailable)+'</span>'+button('volume-down','−',M.volume==null)+button('volume-up','+',M.volume==null)+'</div>'+(M.muted?rowButton('unmute',copy.unmute,''):''))+
   group(copy.house,(label?'<p data-fid="gn-thermostat-label">'+esc(label)+'</p>':'<p data-fid="gn-thermostat-label" hidden></p>')+rowButton('cabin','Cabin climate','',!O.data.state.climate)+rowButton('comfort',copy.comfort,'',!O.data.state.climate?.comfort?.ready))+
   group(copy.screen,rowButton('look',copy.when,O.app?.nightLook()==='clock'?copy.clock:copy.black))+
   group(copy.try,rowButton('try-night',copy.tryNight,'')+rowButton('try-alarm',copy.tryAlarm,''))+
   group(copy.settings,rowButton('settings',copy.settings,''));
 }
 const rowButton=(id,label,value,disabled=false)=>row(id,label,value,disabled);
 function html(){
  const s=ensure(),M=model(),off=offLabel(),n=resolve();
  const at=valid(s.at)?new Date(s.at):null,now=O.now(),today=at&&O.sleepSchedule.dateKey(at)===O.sleepSchedule.dateKey(now);
  const caption=at?copy.wake+' · '+(today?'Today':O.sleepSchedule.dateKey(new Date(+at-86400000))===O.sleepSchedule.dateKey(now)?'Tomorrow':at.toLocaleDateString('en-US',{month:'short',day:'numeric'}))+', '+at.toLocaleDateString('en-US',{weekday:'long'}):copy.wake;
  const total=at?Math.max(0,Math.round((+at-O.nowMs())/60000)):0;
  const changed=s.at!==s.initial||isChanged(s);
  const sub=!at?copy.choose:!s.alarm?copy.sleepIn:'In '+Math.floor(total/60)+' h '+total%60+' min'+(changed?' · '+copy.changed:'');
  const tv=O.isTV;
  let wake=asleep()?'<div class="gn-next" data-fid="gn-next">'+esc(nextLine(n))+'</div>'+ (O.wakeDelay?.available()?row('delay',copy.delay,''):''):
   '<p class="gn-caption">'+esc(caption)+'</p><div class="gn-time">'+(!tv?button('earlier','−',!at):'')+button('time',at?esc(O.time.text(at)):'—',false,'gn-clock')+(!tv?button('later','+',!at):'')+'</div><p class="gn-sub">'+esc(sub)+'</p>';
  if(s.picker)wake+='<div class="gn-picker"><label>'+copy.choose+' <input type="time" aria-label="Wake time" data-gn-time value="'+esc(s.picked)+'"></label><div>'+button('pick-hour-down','Hour −',!s.picked)+button('pick-hour-up','Hour +',!s.picked)+button('pick-minute-down','Minute −',!s.picked)+button('pick-minute-up','Minute +',!s.picked)+button('pick-now','Use current time')+button('pick-apply','Apply',!s.picked)+button('pick-back','Back')+'</div></div>';
  return '<div class="gn-screen'+(night()?' gn-night':'')+(s.more?' gn-expanded':'')+(tv?' gn-tv':'')+'" data-goodnight><header><h2>'+copy.title+'</h2>'+button('close',copy.close)+'</header><div class="gn-columns"><div class="gn-default">'+wake+'<div class="gn-prefs">'+(!asleep()?row('alarm',copy.alarm,s.alarm?copy.on:copy.off):'')+button('sound','<span>'+copy.sound+(s.sound?'<small>'+esc(s.sound)+'</small>':'')+'</span><b>'+(s.soundOn?copy.on:copy.off)+'</b>',false,'gn-row')+(O.roles.get('sleep_sound_on')==='screens'?'<p class="gn-sub">'+copy.deviceSound+'</p>':'')+(off?(O.data.contract===3?row('scope',off,s.scope==='house'?copy.whole:copy.bedroom):'<p class="gn-row" data-fid="gn-scope">'+esc(off)+' · '+copy.whole+'</p>'):'')+'</div>'+button('go',asleep()?copy.wakeNow:copy.title,s.busy,'gn-primary')+(!O.data.status.connected?'<p class="gn-sub" data-fid="gn-offline">'+copy.offline+'</p>':'')+button('more',s.more?copy.fewer:copy.more,false,'gn-more').replace('data-gn="more"','data-gn="more" aria-expanded="'+s.more+'"')+'<p role="status" class="gn-sub">'+esc(s.error||'')+'</p></div><aside class="gn-options"'+(s.more?'':' hidden')+'>'+moreHtml(s)+'</aside></div></div>';
 }
 function roots(){return modal?[modal.querySelector('[data-goodnight]')].filter(Boolean):[...D.querySelectorAll('#v-night [data-goodnight]')];}
 function render(fid){const active=fid||D.activeElement?.dataset.fid;for(const root of roots()){const holder=D.createElement('div');holder.innerHTML=html();root.replaceWith(holder.firstChild);}if(active)focus(active);}
 function focus(fid){const root=roots()[0];const b=root?.querySelector('[data-fid="'+fid+'"]');if(b&&!b.disabled){b.focus({preventScroll:true});b.scrollIntoView?.({block:'nearest'});}}
 function open(){if(modal)return;restore=D.activeElement;draft=seed();opening=O.nowMs();modal=D.createElement('div');modal.className='goodnight-modal';modal.setAttribute('role','dialog');modal.setAttribute('aria-modal','true');modal.setAttribute('aria-label',copy.title);modal.innerHTML=html();D.body.append(modal);O.app?.goodnightVisibility?.(true);focus(asleep()?'gn-close':'gn-go');}
 function close(){if(committing){O.app?.goodnightTouch?.();return;}if(modal){modal.remove();modal=null;O.app?.goodnightVisibility?.(false);restore?.focus();}else O.app?.setWorkspace('home',{navigationOnly:true});draft=null;}
 function changeTime(time){if(!O.sleepSchedule.time(time))return;const s=ensure(),at=new Date(s.at||O.nowMs()),[h,m]=time.split(':').map(Number);at.setHours(h,m,0,0);if(!s.at&&+at<=O.nowMs())at.setDate(at.getDate()+1);s.at=+at;s.alarm=true;s.clear=false;}
 function shift(delta){const s=ensure();if(s.at){s.at+=delta*60000;s.alarm=true;s.clear=false;}}
 function gesture(fn){return O.data.contract===3?O.data.client.userGesture(fn):fn();}
 const call=(name,args)=>gesture(()=>O.data.call(name,args));
 async function commit(){
  const s=ensure();if(committing)return;
  if(asleep()){const p=call('night.wake',{});p?.catch(()=>{});return close();}
  if(s.alarm&&s.at&&s.at<=O.nowMs()){s.error='Choose a future wake time.';return render();}
  committing=s.busy=true;O.app.goodnightSubmitting=true;render('gn-go');
  const M=model(),sound=s.soundOn?s.sound:'Off',plan={at:s.at,alarm:s.alarm,sound,scope:s.scope};
  try{
   if(O.data.status.connected){
    if(s.clear)await call('schedule.edit',{field:'override.clear'});
    else if(s.alarm&&s.at&&(s.at!==s.initial||!M.days?.find(d=>d.key===key(s.at))?.on))await call('alarm.override',{datetime:O.sleepSchedule.dateKey(s.at)+' '+hm(s.at)+':00'});
    if(O.data.contract===3){
     if(!!M.master!==s.alarm)await call('alarm.master',{on:s.alarm});
     if(sound!==s.initialSound)await call('sleep.sound',{option:sound});
    }
    const args={...(O.data.contract===3?{}:{alarm:s.alarm}),...(sound!==s.initialSound?{sound}:{}),...(O.data.contract===3&&s.scope==='bedroom'?{scope:'bedroom'}:{})};
    const answer=await call('sleep.goodnight',args);
    if(answer===false||answer?.ok===false||answer?.result==='refused')throw Error(copy.refused);
   }
   if(s.sound)O.store.set('goodnight.sound.last',s.sound);
   committing=false;close();O.app?.finishGoodnight(plan);
  }catch(e){committing=false;close();O.app?.finishGoodnight(plan,true);}
  finally{committing=false;O.app.goodnightSubmitting=false;}
 }
 function action(id){
  const s=ensure();if(s.busy||committing)return;
  if(id==='close')return close();if(id==='go')return commit();
  if(id==='more'){s.more=!s.more;render(s.more?null:'gn-more');if(s.more){const first=roots()[0]?.querySelector('.gn-options button:not(:disabled)');first?.focus();}return;}
  if(id==='alarm')s.alarm=!s.alarm;
  else if(id==='sound'){s.soundOn=!s.soundOn&&!!s.sound;}
  else if(id==='scope')s.scope=s.scope==='house'?'bedroom':'house';
  else if(id==='earlier')shift(-15);else if(id==='later')shift(15);
  else if(id==='time'){s.picker=true;s.picked=s.at?hm(s.at):'';}
  else if(id.startsWith('pick-')){
   if(id==='pick-now')s.picked=hm(O.nowMs());
   else if(id==='pick-back')s.picker=false;
   else if(id==='pick-apply'){changeTime(s.picked);s.picker=false;}
   else if(s.picked)s.picked=O.sleepSchedule.shift(s.picked,(id.includes('hour')?60:1)*(id.endsWith('down')?-1:1));
  }
  else if(id==='weekly'){const day=model().days?.find(d=>d.key===key(s.at));if(day?.time){changeTime(day.time);s.clear=true;s.source='weekly';}}
  else if(['weekday','weekend','event'].includes(id)){const t=id==='event'?O.views.suggestWake?.()?.time:model().days?.find(d=>(id==='weekday'?!['saturday','sunday'].includes(d.key):['saturday','sunday'].includes(d.key))&&d.time)?.time;if(t)changeTime(t);}
  else if(id==='delay')return O.wakeDelay.open();
  else if(id.startsWith('sound-')){const sound=(model().sounds||[]).filter(x=>!/^off$/i.test(x))[+id.slice(6)];if(sound){s.sound=sound;s.soundOn=true;}}
  else if(id==='look')O.config.set('sleep.look',O.app.nightLook()==='clock'?'black':'clock');
  else if(id.startsWith('volume-')){const M=model();call('sleep.volume',{value:O.clamp(M.volume+(id.endsWith('up')?1:-1)*Math.max(2,M.volStep||1),M.volMin??0,M.volMax??100)})?.catch(()=>{});}
  else if(id==='unmute')call('sleep.unmute',{})?.catch(()=>{});
  else if(id==='who'){const day=model().days?.find(d=>d.key===key(s.at)),opts=O.model.crewOptions();if(day)call('alarm.crew',{day:day.key,crew:opts[(opts.indexOf(day.crew)+1)%opts.length]})?.catch(()=>{});}
  else if(id.startsWith('upby-')){const day=model().days?.find(d=>d.key===key(s.at));if(day)call('alarm.upBy',{day:day.key,time:O.sleepSchedule.shift(day.upBy&&day.upBy!=='00:00'?day.upBy:day.time,id.endsWith('up')?15:-15)})?.catch(()=>{});}
  else if(['schedule','comfort','cabin','settings'].includes(id)){if(modal)modal.hidden=true;D.body.classList.toggle('gn-child-night',!!night());O.app?.goodnightDestination?.(id);child=id;O.app?.goodnightTouch?.();return;}
  else if(['try-night','try-alarm'].includes(id)){close();O.app?.goodnightDestination?.(id);return;}
  render('gn-'+id);
 }
 function activeRoot(){if(child||D.querySelector('.wake-delay'))return null;return modal?.querySelector('[data-goodnight]')|| (O.app?.ws==='night'?D.activeElement?.closest?.('[data-goodnight]'):null);}
 function keydown(e){if(child&&['Home','BrowserHome'].includes(e.key)){e.preventDefault();e.stopImmediatePropagation();discardChild();return;}const root=activeRoot();if(root)O.app?.goodnightTouch?.();if(!root||['MediaPlayPause','AudioVolumeUp','AudioVolumeDown','AudioVolumeMute'].includes(e.key))return;if(e.target?.matches?.('[data-gn-time]')&&!['Escape','Backspace','BrowserBack','Home','BrowserHome','Tab'].includes(e.key))return;
  e.preventDefault();e.stopImmediatePropagation();if(e.repeat||committing)return;
  if(['Home','BrowserHome'].includes(e.key))return close();
  if(['Escape','Backspace','BrowserBack'].includes(e.key)){if(ensure().picker){draft.picker=false;return render('gn-time');}if(ensure().more){draft.more=false;return render('gn-more');}return close();}
  const current=D.activeElement,id=current?.dataset.gn;
  if((e.key==='Enter'||e.key===' ')&&O.nowMs()-opening>=400)return action(id);
  if(e.key==='ArrowLeft'||e.key==='ArrowRight'){
   const delta=e.key==='ArrowLeft'?-15:15;
   if(id==='time'&&!asleep()){shift(delta);return render('gn-time');}
   if(['alarm','sound','scope','look','who'].includes(id))return action(id);
   if(e.key==='ArrowLeft'&&current?.closest('.gn-options'))return focus('gn-more');
   return;
  }
  if(['ArrowUp','ArrowDown','Tab'].includes(e.key)){
   const more=current?.closest('.gn-options'),area=more?root.querySelector('.gn-options'):root.querySelector('.gn-default');
   const list=[...((e.key==='Tab'?root:area).querySelectorAll('button:not(:disabled),input'))].filter(b=>!b.closest('[hidden]'));
   const i=list.indexOf(current),delta=e.key==='ArrowUp'||e.shiftKey?-1:1;list[Math.max(0,Math.min(list.length-1,i+delta))]?.focus();
  }
 }
 D.addEventListener('keydown',keydown,true);
 D.addEventListener('keyup',e=>{if(activeRoot()&&!['MediaPlayPause','AudioVolumeUp','AudioVolumeDown','AudioVolumeMute'].includes(e.key)){e.preventDefault();e.stopImmediatePropagation();}},true);
 D.addEventListener('click',e=>{const b=e.target.closest?.('[data-gn]');if(!b)return;e.preventDefault();e.stopImmediatePropagation();if(!b.disabled)action(b.dataset.gn);},true);
 D.addEventListener('pointerdown',e=>{if(e.target.closest?.('[data-goodnight]')){O.app?.goodnightTouch?.();e.stopImmediatePropagation();}},true);
 D.addEventListener('change',e=>{if(e.target.matches?.('[data-gn-time]')){ensure().picked=e.target.value;render('gn-pick-apply');}},true);
 O.data.on((topic,event)=>{if(['sleep','model','all','client'].includes(topic)||topic==='wall-event'&&['wake_delayed','wake_cancelled'].includes(event?.action)){
  D.querySelectorAll('[data-fid="gn-next"]').forEach(el=>el.textContent=nextLine());
  if(roots().length&&!committing){if(!draft?.initial&&draft?.at==null){const wasMore=draft?.more;draft=seed();draft.more=!!wasMore;}render();}
 }});
 function resume(){if(!child)return false;child=null;D.body.classList.remove('gn-child-night');if(modal)modal.hidden=false;opening=O.nowMs();render('gn-more');O.app?.goodnightTouch?.();return true;}
 function discardChild(){child=null;D.body.classList.remove('gn-child-night');O.app?.goodnightChildClose?.();close();}
 O.goodnight={copy,resolve,nextLine,html,open,close,night,resume,childOpen:()=>!!child,active:()=>!!activeRoot(),focusPrimary:()=>focus(asleep()?'gn-close':'gn-go'),reset(){draft=seed();opening=O.nowMs();},native(name){if(child&&name==='home'){discardChild();return true;}if(!activeRoot())return false;if(name==='back'){if(ensure().more){draft.more=false;render('gn-more');}else close();return true;}if(name==='home'){close();return true;}return ['menu','fast-forward'].includes(name);}};
})();
