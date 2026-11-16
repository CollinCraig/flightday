/* House-only G16/G10 journal. Adapters persist secrets in the platform credential vault. */
(function(root){'use strict';
const KEYS=Object.freeze(['name','areas','homeTiles','nightLook','ambient','theme','brightness','nightBehavior','nightBrightness']);
const deleteLegacyCredentialOn='final';
const fail=code=>Object.assign(Error(code),{code});
function importBlob(source,at){
 if(!source||typeof source!=='object'||Array.isArray(source))return null;
 const prefs=Object.fromEntries(KEYS.filter(k=>Object.hasOwn(source,k)).map(k=>[k,source[k]]));
 prefs.imported_from='hub';prefs.imported_at=at;
 if(new TextEncoder().encode(JSON.stringify(prefs)).length>16384)throw fail('prefs_too_large');return prefs;
}
class HouseSwitchMigration {
 constructor(adapter){this.a=adapter;this.job=null;}
 run(){if(this.job)return this.job;this.job=this.advance().finally(()=>{this.job=null;});return this.job;}
 async requireLive(){
  const info=await this.a.info();
  if(!info||!['live','final'].includes(info.switch_state)||info.legacy_hold===true)throw fail('switch_not_live');
  if(!await this.a.safe())throw fail('deferred');
  return info;
 }
 async advance(){
  const a=this.a;let j=await a.load();
  if(j?.finalSeen&&['finalizing','final'].includes(j.phase))return this.finalize(j);
  const info=await a.info();
  if(j?.phase==='complete'&&info.switch_state==='final')return this.finalize(j);
  if(!['live','final'].includes(info.switch_state)||info.legacy_hold===true)return 'legacy';if(!await a.safe())return 'deferred';
  if(!j){j={version:1,phase:'intent',legacy_id:a.screen.legacy_id,screen_id:a.screen.id,old:await a.oldCredential(),secret:a.secret()};await a.save(j);}
  if(j.version!==1||j.legacy_id!==a.screen.legacy_id)throw fail('migration_identity_changed');
  if(j.phase==='intent'){
   if(j.retryAt>(a.nowMs?.()??Date.now()))return 'pending';delete j.retryAt;
   j.phase='starting';await a.save(j);
   let pair;try{await this.requireLive();pair=await a.start(j);}catch(e){if(['invalid_args','unauthorized','invalid','admin_required'].includes(e.code)){j.phase='blocked';j.failure=e.code;await a.save(j);}if(['switch_held','too_many_pending','rate_limited','pairing_disabled','not_local'].includes(e.code)){j.phase='intent';j.retryAt=(a.nowMs?.()??Date.now())+Math.max(1,e.retryAfter||3)*1000;await a.save(j);}throw e;}j={...j,phase:'code',code:pair.code,expires_at:pair.expires_at,poll_interval_s:pair.poll_interval_s||3};await a.save(j);
  }
  if(j.phase==='starting')return this.repair(j);
  if(['code','approving'].includes(j.phase)){
   // On resume after an uncertain approval, poll first. An approved token must not be consumed twice.
   if(j.phase==='code'){j.phase='approving';await a.save(j);await this.requireLive();try{await a.approve(j);}catch(e){if(['invalid_args','unauthorized','invalid','admin_required'].includes(e.code)){j.phase='blocked';j.failure=e.code;await a.save(j);}else if(e.code==='switch_held'){j.phase='code';await a.save(j);}throw e;}j.phase='approved';await a.save(j);}
  }
  if(['approved','approving'].includes(j.phase)){
   const wasApproving=j.phase==='approving';await a.waitToPoll?.(j);j.phase='polling';await a.save(j);
   await this.requireLive();let reply;try{reply=await a.poll(j);}catch(e){if(e.code==='switch_held'){j.phase=wasApproving?'approving':'approved';await a.save(j);}throw e;}
   if(reply.status==='pending'){
    j.phase=wasApproving?'code':'approved';await a.save(j);return 'pending';
   }
   if(reply.status!=='approved'||typeof reply.access_token!=='string'||!reply.access_token||!reply.screen?.id||reply.screen.legacy_id!==j.legacy_id||j.screen_id&&reply.screen.id!==j.screen_id){j.phase='blocked';await a.save(j);throw fail('pair_identity_mismatch');}
   j={...j,phase:'candidate',candidate:{token:reply.access_token,screen:reply.screen}};await a.save(j);
  }
  if(j.phase==='polling')return this.repair(j);
  if(j.phase==='candidate'){
   await this.requireLive();await a.authenticate(j);j.phase='authenticated';await a.save(j);
  }
  if(j.phase==='authenticated'){await this.requireLive();if(!await a.safe())return 'deferred';await a.activate(j);j.phase='active';await a.save(j);}
  if(j.phase==='active'){
   if(!j.prefs){const hub=await a.hubPrefs();j.prefs=importBlob(hub?.screens?.[j.legacy_id],a.now());j.noPrefs=j.prefs===null;await a.save(j);}
   if(!j.noPrefs){await this.requireLive();const result=await a.setPrefs(j);if(typeof result?.applied!=='boolean'||!result.prefs||typeof result.prefs!=='object'||Array.isArray(result.prefs))throw fail('invalid_import_result');j.prefs=result.prefs;}
   j.phase='complete';delete j.secret;delete j.code;await a.save(j);if(j.prefs&&!j.noPrefs)await a.acceptPrefs?.(j.prefs);await a.markImported(j);return info.switch_state===deleteLegacyCredentialOn?this.finalize(j):'complete';
  }
  if(j.phase==='complete'){await a.markImported(j);return info.switch_state===deleteLegacyCredentialOn?this.finalize(j):'complete';}
  throw fail('invalid_migration_phase');
 }
 async repair(j){
  if(j.candidate||!j.old?.token)throw fail('repair_required');
  j.recoveryAttempts=(j.recoveryAttempts||0)+1;j.phase='intent';
  j.retryAt=(this.a.nowMs?.()??Date.now())+Math.min(300000,3000*2**Math.min(j.recoveryAttempts-1,7));
  j.secret=this.a.secret();delete j.code;delete j.expires_at;await this.a.save(j);return 'pending';
 }
 async finalize(j){
  if(!j.candidate)throw fail('invalid_final_state');
  if(j.old?.token){
   j.finalSeen=true;j.phase='finalizing';await this.a.save(j);
   await this.a.eraseLegacyLocal(j);
   j.old={hubURL:j.old.hubURL,hubToken:j.old.hubToken};j.phase='final';await this.a.save(j);
  }
  if(!j.finalLogged){this.a.log('legacy credential deleted');j.finalLogged=true;await this.a.save(j);}
  return 'complete';
 }

}
const api={KEYS,importBlob,HouseSwitchMigration,deleteLegacyCredentialOn};
if(typeof module==='object'&&module.exports)module.exports=api;else if(root.OW)root.OW.houseSwitchMigration=api;
})(typeof window==='object'?window:globalThis);
