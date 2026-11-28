/* HC-W3–W5: offline-model room board; existing tiles remain the sheet content. */
(function(){
'use strict';
const O=window.OW,esc=O.esc;
// REMOVE-AFTER: Stage B (panel on the v3 protocol). HC-W13.
// legacyHouseModel defaults on only for contract-2 house builds; false restores the old input.
// Read-only projection of already selected provider rows and raw registries. No transport or controls.
let legacyCache,lastAdmitted,pendingAdmission;
const admissionSettledMs=30000;
function admitted(m){if(!m?.lists||!m.entity_info||!m.config?.rooms?.length)return false;const c=O.houseRooms.coverage(m),lights=O.houseRooms.inventory(m).filter(e=>['light','switch'].includes(e.kind));return c.percentWithArea>=80&&(!lights.length||lights.filter(e=>m.entity_info[e.id]?.area_id).length/lights.length>=.8);}
// Layout metadata only. Live states and permission/dispatch guards are never cached.
function retainAdmission(value,p,client){
 const now=O.nowMs?O.nowMs():Date.now(),previous=lastAdmitted?.provider===p&&lastAdmitted?.client===client?lastAdmitted.value:null;
 const complete=client?.contract===2&&client.ready!==false&&p.status?.connected!==false&&p.houseSnapshotComplete!==false;
 if(complete&&previous&&lastAdmitted.source===value){pendingAdmission=null;return previous;}
 const missing=previous&&O.houseRooms.inventory(previous).some(e=>!p.states?.[e.id]||previous.entity_info[e.id]?.area_id&&!value?.entity_info?.[e.id]?.area_id);
 if(complete&&admitted(value)&&!missing){lastAdmitted={provider:p,client,source:value,value:JSON.parse(JSON.stringify(value))};pendingAdmission=null;return value;}
 if(!previous)return value;
 if(!complete){pendingAdmission=null;return previous;}
 const signature=JSON.stringify([value?.config,value?.lists,value?.entity_info]);
 if(pendingAdmission?.signature!==signature)pendingAdmission={signature,since:now};
 if(now-pendingAdmission.since<admissionSettledMs)return previous;
 // Existing render events evaluate settlement. No new repaint timer.
 lastAdmitted=admitted(value)?{provider:p,client,source:value,value:JSON.parse(JSON.stringify(value))}:null;
 pendingAdmission=null;return value;
}
function legacyHouseModel(){
 const client=O.data.client,p=O.data.provider,c=O.model.config;
 if((client?.contract!==2&&!(client?.contract==null&&lastAdmitted?.client===client))||O.host?.info?.flavor==='public'||!O.haClient?.isHouse()||O.config.get('legacyHouseModel')===false||!p){lastAdmitted=null;pendingAdmission=null;return null;}
 if(!p.roleInput||!c)return retainAdmission(null,p,client);
 const stamp=[p,p.houseRevision,p.roleInput,p.states,c,JSON.stringify(c)];
 if(legacyCache&&stamp.every((x,i)=>x===legacyCache.stamp[i]))return retainAdmission(legacyCache.value,p,client);
 const entities=new Map((p.roleInput.entities||[]).map(e=>[e.entity_id,e])),devices=new Map((p.roleInput.devices||[]).map(d=>[d.id,d]));
 const info=Object.fromEntries(Object.values(p.states||{}).map(st=>{const e=entities.get(st.entity_id),d=devices.get(e?.device_id);return [st.entity_id,{area_id:e?.area_id||d?.area_id||null,name:st.attributes?.friendly_name||e?.name||null}];}));
 // Reuse the legacy provider's conservative selection, including its hidden/disabled guards.
 const live=st=>!['unavailable','unknown'].includes(st.state);
 const lights=(O.data.state.lights||[]).map(e=>e.id);
 const speakers=p.ents('media_player').filter(live).filter(st=>p.platform(st)==='sonos'||p.platform(st)==='apple_tv'&&(st.attributes?.device_class==='speaker'||/homepod/i.test(st.entity_id))).map(st=>st.entity_id);
 const tvs=(c.roles?.tvs||[]).map(t=>t.media_player).filter(id=>p.states[id]);
 const scenes=(O.data.state.scenes||[]).filter(s=>s.ha).map(s=>s.id);
 const value={config:c,lists:{lights,speakers,tvs,scenes},entity_info:info};legacyCache={stamp,value};return retainAdmission(value,p,client);
}
// REMOVE-AFTER: Stage B (panel on the v3 protocol). HC-W13: remove the fallback with its helper.
const model=()=>O.data.client?.model||legacyHouseModel();
const states=()=>O.data.client?.p?.states||{};
const data=()=>O.data.state;
const quiet=()=>!!data()?.launch?.sleeping||states()['input_boolean.sleep_mode']?.state==='on'||states()[O.data.client?.model?.entities?.sleep_mode]?.state==='on'||!!(O.model.isBedroom?.()&&[20,21,22,23,0,1,2,3].includes(new Date(O.nowMs()).getHours()));
const viewOnly=()=>O.data.client?.info?.principal==='screen'&&O.model.screen()?.control==='none';
function usable(){return admitted(model());}
const rooms=()=>O.houseRooms.group(model(),states()).rooms;
function control(label,act,arg,cls='',a11y=''){
 const c=O.data.client,p=c?.p,ids=act==='light.all'?(model()?.lists.lights||[]):['light.toggle','scene'].includes(act)?[arg]:[];
 const blocked=act!=='house.open'&&(c?.ready===false||p?.status?.connected===false||p?.houseSnapshotComplete===false||ids.some(id=>!states()[id]||['unknown','unavailable'].includes(states()[id].state)));
 if(blocked)return '<button disabled aria-disabled="true" class="'+cls+'">'+label+'</button>';
 return viewOnly()?(['scene','light.all'].includes(act)?'':'<span class="'+cls.split(' ').filter(c=>c!=='btn').join(' ')+'">'+label+'</span>'):'<button class="'+cls+'" data-focus data-fid="hb-'+esc(encodeURIComponent(act+'-'+arg))+'" data-act="'+act+'" data-arg="'+esc(arg)+'"'+(a11y?' aria-label="'+esc(a11y)+'"':'')+'>'+label+'</button>';}
const open=(label,dest,cls='',a11y='')=>control(label,'house.open',dest,cls,a11y);
const ages=new Map();function ago(at){const key=at+':'+Math.floor(O.nowMs()/60000);if(!ages.has(key)){if(ages.size>100)ages.clear();ages.set(key,O.fmt.ago(at));}return ages.get(key);}
const checks=()=>O.integrations?.checks?.()||[];
function climateText(){const c=data().climate;if(!c?.available)return 'Thermostat unavailable'+(c?.at?' · as of '+O.fmt.hm(c.at):'');return c.mode==='off'?'Off · stays off':[O.climate.mode(c.mode),O.climate.activity(c.action),c.target!=null?'Set '+O.climate.fmt(c.target,c.unit):'',c.comfort?.enabled?'Comfort · '+({day:'Day schedule',night:'Night schedule',wake:'Wake schedule'}[c.comfort.period]||'Schedule'):''].filter(Boolean).join(' · ');}
function vital(key,title,value,detail,dest){return '<article class="hb-vital" data-vital="'+key+'">'+open('<span class="hb-label">'+title+'</span><strong>'+esc(value)+'</strong><span>'+esc(detail)+'</span>',dest,'hb-vital-open',key==='checks'?'House check':key==='inside'?'Climate':'')+'</article>';}
function vitals(){const s=data(),m=model(),r=rooms(),lights=r.flatMap(r=>r.lights),on=lights.filter(l=>l.on).length,c=s.climate,cs=checks();let h='';
if(m.config.roles.thermostat)h+=vital('inside','Inside',c?.available?O.climate.fmt(c.current,c.unit):'—',climateText(),'thermostat');
if(lights.length)h+=vital('lights','Lights',String(on),'of '+lights.length+' on · '+(r.filter(r=>r.lit).map(r=>r.name).join(', ')||'All off'),'lights');
if(lights.length)h=h.replace(/<\/article>$/,'<div class="hb-pips" aria-hidden="true">'+lights.map(l=>'<i class="'+(l.on?'is-on':'')+'"></i>').join('')+'</div></article>');
if(m.config.roles.security)h+=vital('security','Security',s.security?.armed||'Unavailable',[s.security?.name||'Home alarm',...(s.cameras||[]).filter(c=>c.last).sort((a,b)=>b.last.at-a.last.at).slice(0,1).map(c=>c.last.kind+' · '+ago(c.last.at))].join(' · '),'camEvents');
if(m.config.modules?.house_check===false)return h;
const limit=quiet()?1:cs.length>2?1:2;let detail=!cs.length?'Nothing needs you':cs.slice(0,limit).map(c=>(c.status==='problem'?'△ Warning · ':(quiet()?'△ Needs attention · ':'△ Caution · '))+c.title+(c.detail?' · '+c.detail:'')).join(' / ');if(cs.length>limit)detail+=' · + '+(cs.length-limit)+' more ›';
h+=vital('checks',quiet()?'House check':'Systems check',String(cs.length),detail,'houseCheck');
const safe=cs.slice(0,cs.length>2?1:2).filter(c=>safeFix(c));if(!O.isTV&&!viewOnly())h=h.replace(/<\/article>$/,safe.map(c=>control(esc(c.action.label+' '+(model().entity_info[c.action.target.entity_id]?.name||states()[c.action.target.entity_id]?.attributes?.friendly_name||c.title)),'house.fix',JSON.stringify([c.source,c.key]),'hb-fix')).join('')+'</article>');return h;}
function safeFix(c){return !viewOnly()&&!quiet()&&O.houseCheckActions.classify(c?.action,{lights:model()?.lists?.lights||[],bedroom:!!O.model.isBedroom?.(),night:quiet()})==='one-tap-safe'&&O.integrations.checkAction(c);}
async function fix(key){const c=checks().find(c=>JSON.stringify([c.source,c.key])===key);if(!safeFix(c))return;const a=c.action;try{if(O.data.client.contract===2)await O.data.call('house.fix',{key});else await O.data.client.control(a.domain,a.service,a.target.entity_id,{});}catch(e){O.app.toast?.(e.message||'Action unavailable');}}
function light(l){const known=l.state!=null&&!['unavailable','unknown'].includes(l.state),label=!known?'Unavailable':l.on?(l.kind==='switch'||l.level==null?'On':Math.round(l.level)+'%'):'Off';return (known?control:(label,act,arg,cls)=>'<span class="'+cls+'">'+label+'</span>')('<span>'+esc(l.shortName)+'</span><b>'+label+'</b>','light.toggle',l.id,'hb-chip'+(l.on?' is-on':''),l.name+', '+label+(known?', '+(l.on?'Turn off':'Turn on'):''));}
function reading(r){return r.readings.map(x=>{const st=x.temperatureState,a=st?.attributes||{},raw=x.atThermostat?a.current_temperature:st?.state,n=raw!=null&&raw!==''?Number(raw):NaN;if(!Number.isFinite(n))return '';const at=Date.parse(st?.last_updated||st?.last_changed),fresh=O.data.status.connected&&Number.isFinite(at)&&O.nowMs()-at<90*60000,h=x.humidityState?.state,rh=h!=null&&h!==''&&Number.isFinite(Number(h))?' · '+Math.round(Number(h))+'%':'';return '<div class="hb-reading'+(fresh?'':' is-stale')+'">'+esc(O.climate.fmt(n,a.temperature_unit||a.unit_of_measurement))+rh+(x.atThermostat?'<small>at thermostat</small>':'')+(!fresh?'<small>as of '+(Number.isFinite(at)?esc(O.fmt.hm(at)):'unknown')+'</small>':'')+'</div>';}).join('');}
const dest=d=>({speaker:'sonos',tv:'tv',vacuum:'roborock',camera:'cameras',climate:'thermostat',alarm_control_panel:'camEvents'}[d.kind]);
// Presentation only: room identity and control targets stay in the room model.
function deviceLabel(d,r){
 let name=d.name||d.shortName,words=name.trim().split(/\s+/);
 for(let n=Math.floor(words.length/2);n>0;n--)if(words.slice(0,n).join(' ').toLowerCase()===words.slice(n,n*2).join(' ').toLowerCase()){name=words.slice(n).join(' ');break;}
 const own=r.name.replace(/\((\d+)\)/g,'$1'),normalized=name.replace(/\((\d+)\)/g,'$1');
 return O.houseRooms.shortName(normalized,own,{speaker:'Speaker',tv:'TV'}[d.kind]||d.kind);
}
function sceneLabel(sc){
 const id=sc.id,info=model().entity_info?.[id],friendly=states()[id]?.attributes?.friendly_name||info?.name;
 const override=O.config.get('house')?.labels?.scenes?.[id]||model().config.labels?.scenes?.[id];
 if(typeof override==='string'&&override.trim())return override.trim();
 const raw=[friendly,sc.name,sc.label].find(n=>n&&n!==id)||id;
 return String(raw).replace(/^scene\./,'').replace(/([a-z])([A-Z])/g,'$1 $2').replace(/[_-]+/g,' ').replace(/\s+/g,' ').trim().replace(/\blaunch pre\b/gi,'launch prep').replace(/\bsonos\b/gi,'Sonos').replace(/^./,c=>c.toUpperCase());
}
function room(r){const devices=r.devices.filter(d=>!['light','switch','climate','alarm_control_panel'].includes(d.kind)),findings=checks().filter(c=>r.devices.some(d=>d.id===c.action?.target?.entity_id));const lines=[...findings.map(c=>({label:'△ '+(quiet()?'Needs attention':c.status==='problem'?'Warning':'Caution')+' · '+c.title,dest:'houseCheck'})),...devices.map(d=>({label:deviceLabel(d,r)+' · '+(d.state||'Unavailable'),dest:dest(d)}))];const more=Math.max(0,r.lights.length-3)+Math.max(0,lines.length-2);return '<article class="hb-room'+(r.lit?' is-lit':'')+'" data-room="'+esc(r.area||'whole')+'" style="--lvl:'+r.strength/100+'">'+open(esc(r.name)+(r.outdoor?'<small>Outdoor</small>':''),'room:'+(r.area||'whole'),'hb-room-name',r.name+'. '+r.lights.filter(l=>l.on).length+' of '+r.lights.length+' lights on.')+reading(r)+(!r.devices.length&&!r.readings.length?'<div class="hb-empty">Nothing here</div>':'')+'<div class="hb-chips">'+r.lights.slice(0,3).map(light).join('')+'</div><div class="hb-device-lines">'+lines.slice(0,2).map(d=>open(esc(d.label),d.dest,'hb-device')).join('')+'</div>'+open(more?'+ '+more+' more ›':'Room controls ›','room:'+(r.area||'whole'),'hb-more'+(more?'':' hb-room-controls'))+'</article>';}
function cameras(){return '<h3>Cameras</h3><div class="hb-camera-pair">'+(data().cameras||[]).map(c=>open((quiet()?'<span>Picture hidden at night</span>':'<span class="hb-still" data-camera="'+esc(c.id||c.name)+'" data-still="'+esc(c.state==='privacy'?'':c.still||'')+'"><span class="cam-ph"><span>'+ (c.state==='privacy'?'privacy mode':'no event picture yet')+'</span></span><img hidden alt="'+esc(c.name)+'"></span><span class="hb-label">LAST EVENT · Last-event still</span>')+'<b>'+esc(c.name)+'</b><small>'+esc(c.last?c.last.kind+' · '+ago(c.last.at):c.state||'')+'</small>','cameras','hb-camera')).join('')+'</div>';}
// Load once per supplied still. Keep failures hidden; only a decoded image may paint.
function bindStills(root){for(const box of root.querySelectorAll('.hb-still')){if(box._bound)continue;box._bound=true;const img=box.querySelector('img'),ph=box.querySelector('.cam-ph'),src=box.dataset.still;if(!src){img.remove();continue;}
 const fail=()=>{img.hidden=true;ph.hidden=false;};
 img.onerror=fail;img.onload=()=>{if(!img.naturalWidth||!img.naturalHeight){fail();return;}img.decode().then(()=>{if(img.naturalWidth&&img.naturalHeight){img.hidden=false;ph.hidden=true;}else fail();}).catch(fail);};img.src=src;
}}

function rail(){return '<section class="hb-cameras">'+cameras()+'</section>'+(model().config.roles.thermostat?'<section class="hb-climate"><h3>'+ (quiet()?'Climate':'Cabin climate')+'</h3><p>Thermostat</p>'+open(esc(climateText()),'thermostat','hb-climate-open','Climate')+'</section>':'');}
function dock(){const s=data(),playing=Object.values(states()).find(s=>s.entity_id?.startsWith('media_player.')&&s.state==='playing'),np=playing?{title:playing.attributes.media_title,artist:playing.attributes.media_artist,state:playing.state}:s.nowPlaying,v=states()[model().config.roles.vacuum];return '<section class="hb-scenes"><h3>Scenes</h3><div>'+ (s.scenes||[]).filter(sc=>model().lists.scenes?.includes(sc.id)).map(sc=>control(esc(sceneLabel(sc)),'scene',sc.id,'btn').replace('<button',sc.blocked?'<button disabled aria-disabled="true"':'<button')).join('')+'</div><div>'+control('All off','light.all','0','btn')+(!quiet()?control('All on','light.all','1','btn'):'')+'</div>'+open('All house controls ›','all','hb-more')+'</section><section><h3>Robot vacuum</h3>'+open(esc(v?.state||s.roborock?.state||'Open vacuum controls'),'roborock','hb-summary')+'</section><section><h3>Now playing</h3>'+open(esc(np?.title||'Nothing playing')+'<small>'+esc(np?.artist||np?.state||'')+'</small>'+((s.nowPlaying?.durationSec)?'<div class="np-prog"><i data-progress="np"></i></div>':''),'playing','hb-summary')+'</section>';}
// Reconcile vitals recursively: retain number and text nodes, including on light events.
function reconcile(el,next){for(const a of [...el.attributes])if(!next.hasAttribute(a.name))el.removeAttribute(a.name);for(const a of next.attributes)if(el.getAttribute(a.name)!==a.value)el.setAttribute(a.name,a.value);[...next.childNodes].forEach((n,i)=>{let old=el.childNodes[i];if(!old||old.nodeType!==n.nodeType||old.nodeName!==n.nodeName){const copy=n.cloneNode(true);old?old.replaceWith(copy):el.append(copy);}else if(n.nodeType===3){if(old.nodeValue!==n.nodeValue)old.nodeValue=n.nodeValue;}else reconcile(old,n);});while(el.childNodes.length>next.childNodes.length)el.lastChild.remove();}
function patch(root,html,inPlace=false){if(root._hb===html)return;const t=document.createElement('template');t.innerHTML=html;if(inPlace)reconcile(root,Object.assign(root.cloneNode(false),{innerHTML:html}));else {const old=new Map([...root.querySelectorAll('.hb-still')].map(el=>[el.dataset.camera,el]));for(const box of t.content.querySelectorAll('.hb-still')){const prior=old.get(box.dataset.camera);if(prior&&prior.dataset.still===box.dataset.still)box.replaceWith(prior);}root.replaceChildren(t.content);}bindStills(root);root._hb=html;}
function build(view){view.className='view g-house'+(view.classList.contains('on')?' on':'');view.removeAttribute('style');view.innerHTML='<div class="hb-vitals"></div><div class="hb-rooms"></div><aside class="hb-rail"></aside><div class="hb-dock"></div>';update(view);}
// Skip permission projection and HTML parsing when a region and its policy are unchanged.
function projected(root,html,policy){if(root?._hbRaw===html&&root?._hbPolicy===policy)return null;return O.views.projectedControls(html);}
function region(root,html,policy,inPlace=false){const next=projected(root,html,policy);if(next===null)return;patch(root,next,inPlace);root._hbRaw=html;root._hbPolicy=policy;}
function syncSheet(){if(!quiet())return;const sheet=document.querySelector('#sleep .hb-sheet');for(const el of sheet?.querySelectorAll('[data-int-act=check],[data-act="house.fix"]')||[])el.remove();}
function update(view){syncSheet();view.classList.toggle('hb-quiet',quiet());const c=O.data.client,policy=JSON.stringify([c?.hasEntityInfo,Object.keys(model()?.entity_info||{}).map(id=>[id,c?.permission?.(id)])]);O.focus.preserve(view,()=>{region(view.querySelector('.hb-vitals'),vitals(),policy,true);const grid=view.querySelector('.hb-rooms'),rs=rooms(),keys=rs.map(r=>r.area||'whole');for(const old of [...grid.children])if(!keys.includes(old.dataset.room))old.remove();rs.forEach((r,i)=>{const raw=room(r),key=r.area||'whole';let el=[...grid.children].find(e=>e.dataset.room===key);const html=projected(el,raw,policy);if(html!==null){const t=document.createElement('template');t.innerHTML=html;const next=t.content.firstElementChild;next._hb=html;next._hbRaw=raw;next._hbPolicy=policy;el?el.replaceWith(next):grid.append(next);el=next;}if(grid.children[i]!==el)grid.insertBefore(el,grid.children[i]||null);});region(view.querySelector('.hb-rail'),rail(),policy);region(view.querySelector('.hb-dock'),dock(),policy);});O.focus.syncRooms?.(view);}

let tiles;
function sheet(which){if(viewOnly())return;const selectedRoom=which.startsWith('room:')?rooms().find(r=>(r.area||'whole')===which.slice(5)):null;if(which.startsWith('room:')&&!selectedRoom)return;const view=document.getElementById('sleep');O.app.sheet=true;view.hidden=false;document.getElementById('stage').classList.add('modal-on');let ids=which==='all'?['thermostat','lights','scenes','tv','sonos','favorites','roborock','camFront','camDrive','camLiving','camEvents','houseCheck','playing']:which==='cameras'?['camFront','camDrive','camLiving']:['playing','sonos'].includes(which)?['playing','sonos','favorites']:[which];let title='House',content='';if(which.startsWith('room:')){const r=selectedRoom;title=r.name;content=r.lights.map(light).join('');ids=[...new Set(r.devices.map(dest).filter(Boolean))].flatMap(id=>id==='cameras'?['camFront','camDrive','camLiving']:id==='sonos'?['sonos','favorites']:id);}
content+=ids.filter(id=>tiles[id]&&(!tiles[id].show||tiles[id].show())&&(!tiles[id].needs||O.data.has(tiles[id].needs))).map(id=>'<section class="hb-sheet-tile"><h3>'+esc(typeof tiles[id].title==='function'?tiles[id].title():tiles[id].title)+'</h3>'+tiles[id].render()+'</section>').join('');view.innerHTML='<div class="modal-win hb-sheet"><header><h2>'+esc(title)+'</h2><button class="btn" data-focus data-focus-first data-fid="hb-sheet-close" data-act="sheet.close">Close</button></header><div class="scroll">'+content+'</div></div>';O.views.projectedControls&& (view.innerHTML=O.views.projectedControls(view.innerHTML));for(const b of view.querySelectorAll('[data-int-act=check]')){let key;try{key=JSON.parse(b.dataset.intArg);}catch{b.remove();continue;}const c=checks().find(c=>c.source===key[0]&&c.key===key[1]);if(!safeFix(c)){const domain=c?.action?.domain,to=domain==='climate'?'thermostat':domain==='media_player'?'sonos':domain==='vacuum'?'roborock':domain==='light'||domain==='switch'?'lights':'camEvents';b.outerHTML=open('Open controls ›',to,'btn');}else{b.dataset.act='house.fix';b.dataset.arg=JSON.stringify(key);delete b.dataset.intAct;delete b.dataset.intArg;}}let n=0;for(const e of view.querySelectorAll('[data-focus]'))if(!e.dataset.fid)e.dataset.fid='hb-sheet-'+which+'-'+(e.dataset.act||e.dataset.intAct||e.tagName)+'-'+(e.dataset.arg||e.dataset.intArg||n++);O.focus.enter();}
O.houseBoard={usable,build,update,sheet,fix,safeFix,quiet,viewOnly,syncSheet,install(T){tiles=T;T.houseVitals={render:vitals};T.houseRooms={render:()=>rooms().map(room).join('')};}};
})();
