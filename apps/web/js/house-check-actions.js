/* Pure Systems check action classification (HOUSE-COOLER §14).
 * No dispatch or permission grant. Callers must still use projected controls and
 * the existing authorization path. Light groups are HA light.* entities, subject
 * to the integration's member-scope check; generic group.* stays link-only.
 * `lights` is the current model.lists.lights, never inferred from entity names.
 * This module is intentionally not loaded by today's UI. */
(function(root){
'use strict';
function classify(action,{lights=[],bedroom=false,night=false}={}){
 if(action==null)return 'none';
 if(typeof action!=='object'||Array.isArray(action)||bedroom&&night)return 'link-only';
 const target=action.target;
 if(!target||typeof target!=='object'||Array.isArray(target)||Object.keys(target).some(k=>k!=='entity_id'))return 'link-only';
 const ids=typeof target.entity_id==='string'?[target.entity_id]:target.entity_id;
 if(!Array.isArray(ids)||!ids.length||!ids.every(id=>typeof id==='string'&&/^[a-z_]+\.[a-z0-9_]+$/.test(id)))return 'link-only';
 // No hidden service targets or extra service parameters on a one-tap fix.
 if(action.service_data!=null&&(typeof action.service_data!=='object'||Array.isArray(action.service_data)||Object.keys(action.service_data).length))return 'link-only';
 if(action.data!=null)return 'link-only';
 const domain=action.domain;
 if(['light','switch'].includes(domain)&&action.service==='turn_off'&&ids.every(id=>id.startsWith(domain+'.')&&Array.isArray(lights)&&lights.includes(id)))return 'one-tap-safe';
 if(domain==='media_player'&&action.service==='media_stop'&&ids.every(id=>id.startsWith('media_player.')))return 'one-tap-safe';
 return 'link-only';
}
const api={classify};
if(typeof module==='object'&&module.exports)module.exports=api;else(root.OW=root.OW||{}).houseCheckActions=api;
})(typeof globalThis!=='undefined'?globalThis:this);
