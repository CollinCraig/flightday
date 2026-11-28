/* HC-W1: pure room projection. No discovery, I/O, controls or global model access.
 * Inputs: v3 model (or local config wrapper), HA states, optional HA area labels.
 * Unassigned devices remain reachable via wholeHouse; cameras stay rail-only.
 * Not connected to today's House renderer. JSON vectors are shared with HC-A1. */
(function(root){
'use strict';
const array=v=>Array.isArray(v)?v:[];
const domain=id=>String(id).split('.')[0];
const type={light:'Light',switch:'Plug',speaker:'Speaker',tv:'TV',vacuum:'Vacuum',camera:'Camera',climate:'Thermostat',alarm_control_panel:'Alarm',sensor:'Sensor'};
function shortName(name,room,fallback){
 const escape=s=>s.replace(/[.*+?^${}()|[\]\\]/g,'\\$&');
 const re=new RegExp('(^|[^\\p{L}\\p{N}])'+escape(room)+'(?=$|[^\\p{L}\\p{N}])','giu');
 const stripped=room?name.replace(re,'$1').replace(/^[\s:–—-]+|[\s:–—-]+$/g,'').replace(/\s+/g,' ').trim():name;
 return stripped?stripped[0].toUpperCase()+stripped.slice(1):fallback;
}
function inventory(model={}){
 const c=model.config||model,r=c.roles||{},l=model.lists||{},rows=[],seen=new Set();
 const add=(id,kind)=>{if(typeof id!=='string'||!id.includes('.')||seen.has(id))return;seen.add(id);rows.push({id,kind,domain:domain(id)});};
 array(l.lights).forEach(id=>{if(['light','switch'].includes(domain(id)))add(id,domain(id));});
 array(l.speakers).forEach(id=>add(id,'speaker'));
 array(l.tvs).forEach(id=>add(id,'tv'));
 add(r.vacuum,'vacuum');array(r.cameras).forEach(id=>add(typeof id==='string'?id:id.entity||id.camera,'camera'));
 add(r.thermostat,'climate');add(r.security,'alarm_control_panel');
 array(r.indoor_temperature).forEach(s=>{add(s.temperature,'sensor');add(s.humidity,'sensor');});
 return rows;
}
function group(model={},states={},areas=[]){
 const c=model.config||model,r=c.roles||{},info=model.entity_info||{};
 const stateMap=Array.isArray(states)?Object.fromEntries(states.map(s=>[s.entity_id,s])):states;
 const rooms=[],byArea=new Map();
 for(const room of array(c.rooms)){
  if(!room.area||byArea.has(room.area))continue;
  const label=room.name||model.rooms?.[room.area]?.name||areas.find(a=>a.area_id===room.area)?.name||room.area.replaceAll('_',' ').replace(/^./,s=>s.toUpperCase());
  const row={area:room.area,name:label,kind:room.kind||null,outdoor:room.kind==='outdoor',devices:[],lights:[],readings:[],lit:false,strength:0};rooms.push(row);byArea.set(room.area,row);
 }
 const wholeHouse={area:null,name:'Whole house',kind:null,outdoor:false,devices:[],lights:[],readings:[],lit:false,strength:0};
 const rail=[],entities=inventory(model);
 for(const e of entities){
  if(e.kind==='sensor')continue;
  const area=info[e.id]?.area_id||null,room=byArea.get(area),s=stateMap[e.id];
  const name=info[e.id]?.name||s?.attributes?.friendly_name||type[e.kind];
  const device={...e,name,shortName:shortName(name,room?.name||'',type[e.kind]),area,state:s?.state??null};
  if(e.kind==='camera')rail.push(device);
  if(!room&&e.kind==='camera')continue;
  const target=room||wholeHouse;target.devices.push(device);
  if(['light','switch'].includes(e.kind)){
   const on=s?.state==='on',b=s?.attributes?.brightness;
   const level=on?(e.kind==='switch'?100:!Number.isFinite(b)?null:Math.max(0,Math.min(100,b/255*100))):0;
   target.lights.push({...device,on,level});
   if(on){target.lit=true;target.strength=Math.max(target.strength,Math.max(25,Math.round((level??0)/25)*25));}
  }
 }
 for(const reading of array(r.indoor_temperature)){
  const room=byArea.get(reading.area||info[reading.temperature]?.area_id);
  if(room)room.readings.push({temperature:reading.temperature||null,humidity:reading.humidity||null,temperatureState:stateMap[reading.temperature]||null,humidityState:stateMap[reading.humidity]||null,atThermostat:false});
 }
 const thermostatRoom=byArea.get(info[r.thermostat]?.area_id);
 if(thermostatRoom)thermostatRoom.readings.unshift({temperature:r.thermostat,humidity:null,temperatureState:stateMap[r.thermostat]||null,humidityState:null,atThermostat:true});
 for(const room of [...rooms,wholeHouse]){
  room.lights.sort((a,b)=>Number(b.on)-Number(a.on));
  const order=['speaker','tv','vacuum','camera','climate','alarm_control_panel'];
  room.devices.sort((a,b)=>order.indexOf(a.kind)-order.indexOf(b.kind));
 }
 if(wholeHouse.devices.length)rooms.push(wholeHouse);
 return {rooms,rail,scenes:array(model.lists?.scenes).slice()};
}
function coverage(model={}){
 const c=model.config||model,areas=new Set(array(c.rooms).map(r=>r.area).filter(Boolean)),bindings=new Map();
 for(const reading of array(c.roles?.indoor_temperature)) if(areas.has(reading.area)) for(const id of [reading.temperature,reading.humidity]) if(id) bindings.set(id,reading.area);
 const rows=inventory(model).filter(e=>!['climate','vacuum','alarm_control_panel','camera'].includes(e.kind)),domains={};let withArea=0;
 for(const row of rows){const area=row.kind==='sensor'?(bindings.get(row.id)||model.entity_info?.[row.id]?.area_id):model.entity_info?.[row.id]?.area_id;const has=areas.has(area);withArea+=Number(has);const d=domains[row.domain]||(domains[row.domain]={withArea:0,withoutArea:0});d[has?'withArea':'withoutArea']++;}
 return {total:rows.length,withArea,percentWithArea:rows.length?Math.round(withArea/rows.length*10000)/100:0,rooms:array((model.config||model).rooms).length,domains};
}
const api={group,inventory,shortName,coverage};
if(typeof module==='object'&&module.exports)module.exports=api;else(root.OW=root.OW||{}).houseRooms=api;
})(typeof globalThis!=='undefined'?globalThis:this);
