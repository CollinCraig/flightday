// Optional before/after gate. Private snapshot stays in the ignored runtime file.
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const { screen, source } = require('./test-wake.cjs');
const baseline = process.env.FE_ROLES_BASELINE;
if (!baseline) throw Error('Set FE_ROLES_BASELINE to the preserved pre-roles web directory');
const doc = JSON.parse(fs.readFileSync(path.join(__dirname, '../house.local.json'), 'utf8'));
function map(before){const t=screen({houseConfig:doc.config});try{for(const f of ['climate','roborock','weather-source'])t.w.eval(before?fs.readFileSync(path.join(baseline,'js',f+'.js'),'utf8'):source('js/'+f+'.js'));t.w.eval(before?fs.readFileSync(path.join(baseline,'data.js'),'utf8'):source('data.js'));const O=t.O,P=O.data.providers.HomeAssistantProvider,hub=O.emitter({state:{demo:{}}}),p=new P(hub);O.data=hub;hub.provider=p;p.states=Object.fromEntries(doc.snapshot.states.map(s=>[s.entity_id,s]));p.status.connected=true;p.reg=Object.fromEntries(doc.snapshot.entities.map(e=>[e.entity_id,{platform:e.platform,device:e.device_id,area:doc.snapshot.areas.find(a=>a.area_id===(e.area_id||doc.snapshot.devices.find(d=>d.id===e.device_id)?.area_id))?.name||'',hidden:!!(e.hidden_by||e.disabled_by),category:e.entity_category}]));p.publishWeather=()=>{};p.apply();return JSON.parse(JSON.stringify(hub.state));}finally{t.stop();}}
const before=map(true),after=map(false);let n=0;for(const key of ['climate','roborock','tv','bedroomTv','sonos']){assert.deepEqual(after[key],before[key],key);console.log('PASS recorded live '+key+' unchanged');n++;}
for(const key of ['volume','nightVolume','sonosVol','muted','alarmMax','time','enabled']){assert.deepEqual(after.launch[key],before.launch[key],key);n++;}
for(const a of after.cameras){const b=before.cameras.find(b=>b.id===a.id);assert(b);assert.equal(a.still,b.still);assert.equal(a.slot,b.slot);n++;}
console.log('PASS '+n+' private-house before/after comparisons (no HA requests)');
