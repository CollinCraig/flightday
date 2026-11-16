/* Test-only recorded synthetic HA. Never loaded by index.html. No real credentials or LAN. */
(function(root){
const copy=x=>JSON.parse(JSON.stringify(x));
class FakeV3 {
 constructor(O,{principal='admin',revision=1,error=null,bedroom=false,setupComplete=false,screenState=null,screenCount=1,entityInfo,sceneInfo,ha=null}={}){this.O=O;this.url='http://192.0.2.41:8123';this.calls=[];this.screenState=screenState;this.screenCount=screenCount;this.principal=principal;this.error=error;this.consumed=false;this.ha=ha||{areas:[{area_id:'bedroom',name:'Bedroom'},{area_id:'living',name:'Living room'}]};const suggested=O.roles.suggest(this.ha);this.suggestion={...suggested.config,roles:suggested.roles};this.screen={id:'scr_sample',name:'Sample screen',kind:O.mode==='web'?'browser':O.mode,platform:O.mode==='web'?'web':O.mode==='tv'?'android_tv':'android',tv:null,area:bedroom?(suggested.config.rooms.find(r=>r.kind==='bedroom')?.area||null):(suggested.config.rooms.find(r=>r.kind==='living')?.area||suggested.config.rooms[0]?.area||null),night:bedroom?'dark':'dim',alarm:bedroom||O.mode==='panel',control:'house',wakes_person:null,legacy_id:null};this.model={contract:3,revision,setup_complete:setupComplete,config:{...suggested.config,screens:[this.screen]},rooms:Object.fromEntries((this.ha.areas||[]).map(area=>[area.area_id,{name:area.name}])),people:Object.fromEntries(suggested.config.people.map(person=>[person.id,{name:(this.ha.states||[]).find(row=>row.entity_id===person.person)?.attributes?.friendly_name||person.id}])),entities:{},lists:{},role_meta:{}};this.model.entity_info=entityInfo===undefined?Object.fromEntries((this.ha.states||[]).map(row=>{const entity=this.ha.entities?.find(e=>e.entity_id===row.entity_id),device=this.ha.devices?.find(d=>d.id===entity?.device_id);return [row.entity_id,{name:row.attributes?.friendly_name||row.entity_id,domain:row.entity_id.split('.')[0],area_id:entity?.area_id||device?.area_id||null,platform:entity?.platform||null,controllable:true,reason:null}];})):copy(entityInfo);if(sceneInfo!==undefined)this.model.scene_info=copy(sceneInfo);}
 discover(cb){cb({url:this.url,name:'Sample house',version:'2026.11.1'});return ()=>{};}
 async probe(url){return {url:this.O.onboardingTransport.normalize(url),name:'Sample house',version:'2026.11.1'};}
 async pairStart(secret,name,kind){this.calls.push({type:'pair/start',secretLength:secret.length,name,kind});if(this.screenCount>=32&&this.screenState!=='repair_needed')throw Object.assign(Error(),{code:'too_many_screens'});if(this.error){const code=this.error;if(code==='too_many_pending')this.error=null;throw Object.assign(Error(),{code,retryAfter:4});}this.secret=secret;this.consumed=false;return {code:'7K3Q-M2',expires_at:new Date(Date.now()+600000).toISOString(),poll_interval_s:3,approve_path:'/flightday/pair?code=7K3QM2'};}
 async pairPoll(code,secret){this.calls.push({type:'pair/poll',code,secretMatches:secret===this.secret});if(secret!==this.secret)throw Object.assign(Error(),{code:'code_unknown'});if(this.consumed)throw Object.assign(Error(),{code:'code_used'});this.consumed=true;this.screenState=null;return {status:'approved',screen:copy(this.screen),access_token:'synthetic-test-only',token_type:'long_lived'};}
 async credentials(token){this.stored=token==='synthetic-test-only';} async connect(){if(this.screenState)throw Object.assign(Error(),{code:this.screenState});if(this.revoked)this.principal='screen';} close(){}
 async deleteAdminRefreshToken(){const rows=await this.request({type:'auth/refresh_tokens'});return this.request({type:'auth/delete_refresh_token',refresh_token_id:rows.find(r=>r.is_current).id});}
 async oauth(){return {user:{name:'Sample admin'},screen:this.screen,access_token:'synthetic-test-only'};}
 async request(m){this.calls.push(copy(m));if(this.screenState)throw Object.assign(Error(),{code:this.screenState});if(m.type==='flightday/info')return {contract:3,version:'1.0.0',principal:this.principal,screen_id:this.screen.id,min_client:{web:'2.0.0'}};
 if(m.type==='flightday/model')return copy(this.model);if(m.type==='get_states')return copy(this.ha.states||[]);for(const [type,key]of [['entity','entities'],['device','devices'],['area','areas']])if(m.type==='config/'+type+'_registry/list'){if(this.principal==='screen')throw Object.assign(Error('Screen registry read'),{code:'policy_denied'});return copy(this.ha[key]||[]);}if(m.type==='get_config')return {components:['hacs']};
 if(m.type==='flightday/roles/suggest'){if(this.principal!=='admin')throw Error('Non-admin suggestion request');return copy(this.suggestion);}
 if(m.type==='flightday/config/update'){if(this.principal!=='admin')throw Error('Non-admin write');if(m.base_revision!==this.model.revision)throw Object.assign(Error(),{code:'revision_conflict'});for(const [k,v]of Object.entries(m.patch)){if(k==='roles'&&Object.values(v).some(r=>r&&typeof r==='object'&&'source'in r))throw Error('Stored form on API wire');this.model.config[k]=copy(v);}if(m.accepted!==undefined&&(!Array.isArray(m.accepted)||m.accepted.some(k=>!Object.hasOwn(this.suggestion.roles,k))))throw Error('Invalid accepted roles');if(m.mark_setup_complete!==undefined&&m.mark_setup_complete!==true)throw Error('Setup cannot be cleared');for(const [k,v]of Object.entries(m.patch.roles||{})){this.model.role_meta[k]={source:(m.accepted||[]).includes(k)&&JSON.stringify(v)===JSON.stringify(this.suggestion.roles[k].pick)?'auto':'user'};}if(m.mark_setup_complete)this.model.setup_complete=true;this.model.revision++;return {revision:this.model.revision,model:copy(this.model)};}
 if(m.type==='flightday/pair/approve'){if(this.principal!=='admin')throw Error('Screen cannot self-approve');this.switchApproved=true;return {screen:copy(this.screen)};}
 if(m.type==='auth/refresh_tokens')return [{id:'sample-current',is_current:true},{id:'sample-other',is_current:false}];
 if(m.type==='auth/delete_refresh_token'){if(m.refresh_token_id!=='sample-current'||!this.switchApproved||!this.consumed||!this.stored)throw Error('Unsafe token deletion');this.revoked=true;return {};}
 if(m.type==='flightday/action'){if(m.action==='test_alarm'&&this.screen.area==='bedroom')throw Error('Bedroom preview must be local');return {};}
 throw Error('Unexpected fake request');}
}
/* Shared synthetic /auth/token server. Records grant shape, never credential bodies. */
class FakeOAuth {
 constructor(origin){this.origin=origin;this.codes=new Set();this.serial=0;this.exchanges=0;this.calls=[];this.refreshTokens=new Set();}
 issueCode(){const code='synthetic-code-'+(++this.serial);this.codes.add(code);return code;}
 async exchange(url,init={}){
  const form=new URLSearchParams(init.body),grant=form.get('grant_type');this.calls.push({path:new URL(url).pathname,method:init.method,grant});
  let valid=url===this.origin+'/auth/token'&&init.method==='POST'&&form.get('client_id')===this.origin+'/';
  if(grant==='authorization_code'){valid=valid&&this.codes.delete(form.get('code'));}
  else if(grant==='refresh_token')valid=valid&&this.refreshTokens.has(form.get('refresh_token'));
  else valid=false;
  if(!valid)return {ok:false,status:400,json:async()=>({error:'invalid_grant'})};
  const refresh='synthetic-refresh';this.refreshTokens.add(refresh);const value={access_token:'synthetic-access-'+(++this.exchanges),refresh_token:refresh,expires_in:120,token_type:'Bearer'};
  return {ok:true,status:200,json:async()=>value};
 }
}
root.FakeOnboardingOAuth=FakeOAuth;
root.FakeOnboardingV3=FakeV3;
})(typeof window==='undefined'?globalThis:window);
