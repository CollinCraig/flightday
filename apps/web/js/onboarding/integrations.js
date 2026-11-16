/* S6 optional devices. The alarm clock and Goodnight remain available with none. */
(function(){
'use strict';const O=window.OW,copy=x=>JSON.parse(JSON.stringify(x)),same=(a,b)=>JSON.stringify(a)===JSON.stringify(b),esc=x=>String(x??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const domains={sleep_speaker:['media_player'],alarm_speaker:['media_player'],wake_lights:['light','switch'],ring_lights:['light','switch'],goodnight_off:['light','switch','media_player'],thermostat:['climate'],weather:['weather'],vacuum:['vacuum'],vacuum_map:['image'],cameras:['camera'],doorbell:['event','binary_sensor','camera'],indoor_temperature:['sensor']};
const labels={sleep_speaker:'Sleep speaker',alarm_speaker:'Alarm speaker',wake_lights:'Wake lights',ring_lights:'Lights at liftoff',goodnight_off:'Devices to turn off',thermostat:'Thermostat',weather:'Weather sources',vacuum:'Robot vacuum',vacuum_map:'Vacuum map',cameras:'Cameras',doorbell:'Doorbell',indoor_temperature:'Room readings'};
const listRoles=new Set(['wake_lights','ring_lights','weather','cameras','indoor_temperature','goodnight_off']);
const found=v=>v!=null&&(Array.isArray(v)?v.some(found):typeof v==='string'?!['off','screens','speaker','open_meteo','all','none'].includes(v):typeof v==='object'?Object.values(v).some(found):v===true);
function assign(f,key,value){if(!f.picks[key])return;f.picks[key]={value:copy(value),source:'user'};f.changed.add(key);}
const I=O.onboardingIntegrations={
 choose(f,kind,use){
  if(kind==='speaker'){
   assign(f,'sleep_speaker',use?(f.picks.sleep_speaker?.value||f.suggestion.roles.sleep_speaker.pick):null);
   if(!use)assign(f,'alarm_speaker',null);
   assign(f,'sleep_sound_on',use?'speaker':'screens');
  }else if(kind==='lights')for(const key of ['wake_lights','ring_lights'])assign(f,key,use?f.suggestion.roles[key].pick:[]);
  f.modules.launch_alarm=true;f.modules.goodnight=true;
 },
 toggle(f,id,use){
  if(['goodnight','weather'].includes(id)){
   f.modules[id]=true;
   const keys=id==='weather'?['weather']:['goodnight_off'];
   for(const key of keys)assign(f,key,use?f.suggestion.roles[key].pick:key==='weather'?['open_meteo']:{lights:'none',switches:[],media:'none',except:[]});
  }else f.modules[id]=use;
 },
 async other(f,key){
  if(f.readonly||!domains[key])return;
  if(f.info?.principal==='screen'||f.t.principal==='screen')throw Object.assign(Error('Use a Home Assistant admin account'),{code:'policy_denied'});
  const states=await f.t.request({type:'get_states'}),metadata=f.tier1?await O.onboarding.readTier1Registries(f.t,{oauth:f.authenticated&&f.signedAsPerson}):null;
  const entities=metadata?.entities||Object.entries(f.model?.entity_info||{}).map(([entity_id,row])=>({entity_id,platform:row.platform,area_id:row.area_id,hidden_by:row.reason==='hidden'?'integration':null})),devices=metadata?.devices||[],areas=metadata?.areas||Object.entries(f.model?.rooms||{}).map(([area_id,row])=>({area_id,name:row.name}));
  const registry=new Map(entities.map(e=>[e.entity_id,e])),hidden=new Set(f.model?.config.roles.hidden||[]);
  const rows=states.map(row=>f.tier1?row:{...row,attributes:{...row.attributes,friendly_name:f.model?.entity_info?.[row.entity_id]?.name||row.attributes?.friendly_name}}).filter(row=>(f.tier1||Object.hasOwn(f.model?.entity_info||{},row.entity_id))&&domains[key].includes(row.entity_id.split('.')[0])&&!hidden.has(row.entity_id)&&!registry.get(row.entity_id)?.hidden_by&&!registry.get(row.entity_id)?.disabled_by).sort((a,b)=>String(a.attributes?.friendly_name||a.entity_id).localeCompare(b.attributes?.friendly_name||b.entity_id));
  const value=f.picks[key].value,selected=new Set();
  if(key==='goodnight_off')for(const row of rows){const group=row.entity_id.startsWith('light.')?'lights':row.entity_id.startsWith('switch.')?'switches':'media';if(value[group]==='all'||Array.isArray(value[group])&&value[group].includes(row.entity_id))selected.add(row.entity_id);}
  else if(Array.isArray(value))for(const item of value)selected.add(typeof item==='string'?item:item.entity||item.temperature);
  else if(value)selected.add(value);
  f.roleOther={key,rows,selected,registry,devices,engine:O.roles.suggest({states,entities,devices,areas})};f.render();
 },
 applyOther(f){
  const a=f.roleOther,key=a.key,ids=a.rows.filter(row=>a.selected.has(row.entity_id)).map(row=>row.entity_id),old=f.picks[key].value;
  let value=ids;
  if(key==='goodnight_off')value={lights:ids.filter(id=>id.startsWith('light.')),switches:ids.filter(id=>id.startsWith('switch.')),media:ids.filter(id=>id.startsWith('media_player.')),except:old.except||[]};
  if(key==='goodnight_off'){if(!value.lights.length)value.lights='none';if(!value.media.length)value.media='none';}
  else if(key==='weather')value=[...ids,'open_meteo'];
  else if(key==='cameras')value=ids.map(id=>old.find(c=>c.entity===id)||a.engine.roles.cameras.pick.find(c=>c.entity===id)||{entity:id,slot:'other',last_event:null,battery:true});
  else if(key==='indoor_temperature')value=ids.map(id=>old.find(s=>s.temperature===id)||a.engine.roles.indoor_temperature.pick.find(s=>s.temperature===id)||{temperature:id,humidity:null,area:a.registry.get(id)?.area_id||null,weight:1});
  else if(!listRoles.has(key))value=ids[0]||null;
  assign(f,key,value);f.roleOther=null;f.render();
 },
 render(f,{text,button,names,uses,unset}){
  const roles=f.suggestion?.roles||{},mods=f.modules||f.suggestion?.modules||{},pick=key=>!f.readonly&&f.picks&&Object.hasOwn(f.picks,key)?f.picks[key].value:roles[key]?.pick;
  if(f.roleOther){const a=f.roleOther;return '<h2>'+esc(labels[a.key])+'</h2>'+a.rows.map(row=>'<label><input type="'+(listRoles.has(a.key)?'checkbox':'radio')+'" name="other-role" data-other-entity="'+esc(row.entity_id)+'" '+(a.selected.has(row.entity_id)?'checked':'')+'>'+esc(row.attributes?.friendly_name||row.entity_id)+(row.state==='unavailable'?' · Unavailable':'')+'</label>').join('')+(a.rows.length?'':'<p>No matching devices found</p>')+button('otherRoleApply','Use these',true)+button('otherRoleCancel','Cancel');}
  const goodnightDevices=['wake_lights','ring_lights','sleep_speaker','alarm_speaker'].some(key=>found(roles[key]?.pick))||['lights','speakers'].some(key=>(f.model?.lists?.[key]||[]).length>0);
  function picker(key){
   const r=roles[key];if(!r||!found(r.pick)&&!found(pick(key))&&!(key==='goodnight_off'&&goodnightDevices))return '';
   const current=pick(key),values=[{value:r.pick,summary:'Suggested'},...(r.candidates||[]),{value:unset(key,r.pick),summary:'None'}];
   if(!values.some(v=>same(v.value,current)))values.unshift({value:current,summary:'Chosen'});
   const seen=new Set(),options=values.filter(v=>{const hash=JSON.stringify(v.value);if(seen.has(hash))return false;seen.add(hash);return true;});
   const scope=key==='goodnight_off'?[current.lights==='all'?'All lights':Array.isArray(current.lights)&&current.lights.length?current.lights.length+' lights':null,current.switches?.length?current.switches.length+' plugs':null,current.media==='all'?'All players':Array.isArray(current.media)&&current.media.length?current.media.length+' players':null].filter(Boolean).join(' · '):null;
   const summary=scope||(r.candidates||[]).find(v=>same(v.value,current))?.summary||(!found(current)?'None':same(current,r.pick)?'Suggested':'Chosen');
   return '<details '+(r.ask?'open':'')+'><summary>'+(r.ask?'Needs a choice · ':'')+esc(labels[key]||key.replaceAll('_',' '))+' · '+esc(summary)+'</summary><label>Change<select data-role="'+key+'" '+(f.readonly?'disabled':'')+'>'+options.map(v=>'<option value="'+esc(JSON.stringify(v.value))+'" '+(same(v.value,current)?'selected':'')+'>'+esc(v.summary||v.value)+'</option>').join('')+(domains[key]?'<option value="__other__">Other…</option>':'')+'</select></label></details>';
  }
  const choices=(kind,used)=>button('core:'+kind+':use',text('s6.use_it')).replace('<button ','<button aria-pressed="'+used+'" ')+button('core:'+kind+':notnow',text('s6.not_now')).replace('<button ','<button aria-pressed="'+!used+'" ');
  const speaker=pick('sleep_speaker')||pick('alarm_speaker'),speakerUsed=!!speaker&&pick('sleep_sound_on')!=='screens'&&pick('sleep_sound_on')!=='off';
  const speakerName=(roles.sleep_speaker?.candidates||[]).find(v=>v.value===speaker)?.summary||'Speaker';
  let html='<article><h2>'+text('s6.core_title')+'</h2><p>'+esc(speakerUsed?text('s6.core_speaker',{speaker:speakerName}):text('s6.core_screens'))+'</p>';
  if(found(roles.sleep_speaker?.pick))html+=picker('sleep_speaker')+picker('alarm_speaker')+(f.readonly?'':choices('speaker',speakerUsed));
  if(found(roles.wake_lights?.pick)||found(roles.ring_lights?.pick))html+='<p>Add lights to the dawn</p>'+picker('wake_lights')+picker('ring_lights')+(f.readonly?'':choices('lights',!!pick('wake_lights')?.length||!!pick('ring_lights')?.length));
  html+='</article><h2>'+text('s6.add_more')+'</h2>';
  const integrations=Object.keys(mods).filter(id=>!['launch_alarm','space','countdowns'].includes(id)&&((uses[id]||[]).some(key=>found(roles[key]?.pick))||id==='goodnight'&&goodnightDevices));
  html+='<div class="ob-grid">'+integrations.sort((a,b)=>Number((uses[b]||[]).some(k=>roles[k]?.ask))-Number((uses[a]||[]).some(k=>roles[k]?.ask))).map(id=>'<article><h2>'+esc(names[id]||id)+' · '+(mods[id]?'On':'Off')+'</h2>'+(uses[id]||[]).map(picker).join('')+(f.readonly?'':button('use:'+id,text('s6.use_it'))+button('notnow:'+id,text('s6.not_now')))+'</article>').join('')+'</div><p>'+text('s6.add_later')+'</p>';
  return html+(f.readonly?'<p>Ask a Home Assistant admin to change this</p>'+button('readonlyNext','Continue',true):button('roles',text('s6.confirm'),true)+button('skipRoles','Skip'));
 }
};
})();
