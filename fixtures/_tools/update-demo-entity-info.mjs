// Deterministic person projection for every canonical demo consumer. No HA/network access.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import {fileURLToPath} from 'node:url';
const dir=path.resolve(process.argv[2]||path.join(path.dirname(fileURLToPath(import.meta.url)),'../demo-house'));
const model=JSON.parse(fs.readFileSync(path.join(dir,'model.json'))),ha=JSON.parse(fs.readFileSync(path.join(dir,'ha.json'))),ids=new Set();
function collect(value){if(typeof value==='string'&&/^[a-z_]+\.[a-z0-9_]+$/.test(value))ids.add(value);else if(value&&typeof value==='object')Object.values(value).forEach(collect);}
collect(model.lists);collect(model.config.roles);model.config.screens.forEach(s=>collect(s.tv));
const entities=new Map(ha.entities.map(e=>[e.entity_id,e])),devices=new Map(ha.devices.map(d=>[d.id,d])),states=new Map(ha.states.map(s=>[s.entity_id,s]));
model.entity_info=Object.fromEntries([...ids].sort().map(id=>{const e=entities.get(id)||{},state=states.get(id);if(!state)throw Error('Missing canonical demo entity: '+id);const row={name:e.name||state.attributes?.friendly_name||id,domain:id.split('.')[0],area_id:e.area_id||devices.get(e.device_id)?.area_id||null,platform:e.platform||null,controllable:true,reason:null};if(row.domain==='scene'){const scene=ha.scenes?.[id];if(!scene?.states||!Object.keys(scene.states).length||scene.opaque||scene.readable===false)throw Error('Canonical demo scenes must be runnable');row.scene={opaque:false};}return [id,row];}));
const output=Buffer.from(JSON.stringify(model,null,1)+'\n');fs.writeFileSync(path.join(dir,'model.json'),output);console.log(JSON.stringify({entries:ids.size,modelSha256:crypto.createHash('sha256').update(output).digest('hex')}));
