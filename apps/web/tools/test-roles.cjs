// Pure Node conformance: discover every FE-D5 fixture as it lands. Never talks to HA.
const fs=require('node:fs'),path=require('node:path'),vm=require('node:vm'),assert=require('node:assert/strict');
const root=path.resolve(__dirname,'..');let count=0,failures=0;
const O={config:{get:()=>null,on(){}},params:new URLSearchParams()};const c={window:{OW:O},URLSearchParams};vm.createContext(c);vm.runInContext(fs.readFileSync(root+'/web/js/roles.js','utf8'),c);
const clean=v=>JSON.parse(JSON.stringify(v));
const schema=JSON.parse(fs.readFileSync(root+'/design/contracts/roles.v1.schema.json'));
// Validator for all vocabulary used by this pinned contract (no dependency install).
function validate(v,s=schema,at='$'){
 if(s.$ref)s=s.$ref.split('/').slice(1).reduce((o,k)=>o[k],schema);
 if(s.oneOf){const n=s.oneOf.filter(x=>{try{validate(v,x,at);return true;}catch{return false;}}).length;assert.equal(n,1,at+' oneOf');}
 if(s.const!==undefined)assert.deepEqual(v,s.const,at);
 if(s.enum)assert(s.enum.some(x=>JSON.stringify(v)===JSON.stringify(x)),at+' enum');
 const type=v===null?'null':Array.isArray(v)?'array':typeof v==='object'?'object':Number.isInteger(v)?'integer':typeof v;
 if(s.type)assert([s.type].flat().some(t=>t===type||t==='number'&&type==='integer'),at+' type');
 if(typeof v==='string'){if(s.pattern)assert(new RegExp(s.pattern).test(v),at+' pattern');if(s.minLength!=null)assert(v.length>=s.minLength,at);if(s.maxLength!=null)assert(v.length<=s.maxLength,at);if(s.format==='date')assert(/^\d{4}-\d\d-\d\d$/.test(v)&&new Date(v+'T00:00:00Z').toISOString().slice(0,10)===v,at+' date');}
 if(typeof v==='number'){if(s.minimum!=null)assert(v>=s.minimum,at);if(s.maximum!=null)assert(v<=s.maximum,at);}
 if(Array.isArray(v)){if(s.minItems!=null)assert(v.length>=s.minItems,at);if(s.uniqueItems)assert.equal(new Set(v.map(x=>JSON.stringify(x))).size,v.length,at);if(s.items)v.forEach((x,i)=>validate(x,s.items,at+'['+i+']'));if(s.contains)assert(v.some(x=>{try{validate(x,s.contains,at);return true;}catch{return false;}}),at+' contains');}
 if(v&&type==='object'){for(const key of s.required||[])assert(Object.hasOwn(v,key),at+'.'+key+' required');for(const [key,value]of Object.entries(v)){if(s.properties?.[key])validate(value,s.properties[key],at+'.'+key);else {const matches=Object.entries(s.patternProperties||{}).filter(([pattern])=>new RegExp(pattern).test(key));if(matches.length)for(const [,sub]of matches)validate(value,sub,at+'.'+key);else if(s.additionalProperties===false)assert.fail(at+'.'+key+' extra');}}}
}

function test(name,fn){try{fn();count++;console.log('PASS '+name);}catch(e){failures++;console.error('FAIL '+name+' '+e.message);}}
for(const [scores,pick,confidence] of [[[60,40],'a','high'],[[60,41],'a','low'],[[59],'a','low'],[[29],null,'none'],[[],null,'none']])test('single threshold '+scores,()=>{const r=O.roles.single(scores.map((score,i)=>({value:i?'b':'a',score})));assert.equal(r.pick,pick);assert.equal(r.confidence,confidence);});
test('first room match wins',()=>assert.equal(O.roles.kind('Guest bedroom'),'guest'));
test('empty home keeps devices off',()=>{const r=O.roles.suggest();assert.equal(r.config.roles.sleep_speaker,null);assert.equal(r.config.roles.thermostat,null);assert.deepEqual(clean(r.config.roles.weather),['open_meteo']);});
test('one area bedroom, warm light and ring separation',()=>{const r=O.roles.suggest({areas:[{area_id:'studio',name:'Studio'}],states:[{entity_id:'light.lamp',state:'on',attributes:{friendly_name:'Lamp'}}],entities:[{entity_id:'light.lamp',area_id:'studio'}]});assert.equal(r.roles.bedroom.pick,'studio');assert.deepEqual(clean(r.config.roles.wake_lights),['light.lamp']);assert.deepEqual(clean(r.config.roles.ring_lights),[]);});
test('hidden and diagnostic speakers excluded',()=>{const r=O.roles.suggest({states:[{entity_id:'media_player.test',state:'playing',attributes:{supported_features:516}}],entities:[{entity_id:'media_player.test',hidden_by:'user'}]});assert.equal(r.config.roles.sleep_speaker,null);});
const dir=root+'/fixtures/synthetic-homes';
if(fs.existsSync(dir))for(const file of fs.readdirSync(dir).filter(f=>f.endsWith('.json')).sort()){
 const f=JSON.parse(fs.readFileSync(path.join(dir,file))),input=f.ha||f.input||f,expected=f.expected||{},r=O.roles.suggest({...input,location_name:input.config?.location_name});
 for(const [role,want]of Object.entries(expected.roles||{}))test(file+' '+role,()=>{for(const [k,v]of Object.entries(want))assert.deepEqual(clean(r.roles[role][k]),v);});
 if(expected.home)test(file+' home',()=>assert.deepEqual(clean(r.config.home),expected.home));
 if(expected.rooms)test(file+' rooms',()=>assert.deepEqual(clean(r.config.rooms),expected.rooms));
 if(expected.people)test(file+' people',()=>{assert.equal(r.people.ask,expected.people.ask);assert.deepEqual(clean(r.config.people).map(p=>Object.fromEntries(Object.keys(expected.people.list[0]||{}).map(k=>[k,p[k]]))),expected.people.list);});
 if(expected.defaults)test(file+' defaults',()=>assert.deepEqual(clean(r.defaults),expected.defaults));
 if(f.accepted_config){test(file+' accepted config schema',()=>validate(f.accepted_config));test(file+' built config equals accepted config',()=>assert.deepEqual(clean(r.config),f.accepted_config));}
 if(expected.modules)test(file+' modules',()=>assert.deepEqual(clean(r.config.modules),expected.modules));
}
const house=root+'/web/house.local.json';if(fs.existsSync(house))test('private map explicit null defeats suggestions',()=>{const doc=JSON.parse(fs.readFileSync(house)),config=doc.config||doc;O.config.get=k=>k==='house'?config:null;O.model.local();assert.equal(O.roles.get('sleep_speaker'),config.roles.sleep_speaker);config.roles.thermostat=null;O.model.local({states:[{entity_id:'climate.guess',state:'heat',attributes:{supported_features:1,hvac_modes:['heat','cool']}}]});assert.equal(O.roles.get('thermostat'),null);});
const demoModel=root+'/fixtures/demo-house/model.json';if(fs.existsSync(demoModel))test('canonical demo model feeds the shared role and screen boundary',()=>{const model=JSON.parse(fs.readFileSync(demoModel));O.demo={active:true,fixture:{model}};O.mode='tv';O.model.local();assert.equal(O.model.source,'v3');assert.equal(O.roles.get('thermostat'),model.config.roles.thermostat);assert.deepEqual(clean(O.model.lists),model.lists);assert.equal(O.model.screen()?.id,model.config.screens.find(s=>s.kind==='tv')?.id);delete O.demo;});
test('v3 boundary uses supplied helpers/lists without discovery',()=>{const config=O.roles.suggest().config;O.model.accept({contract:3,config,entities:{wake_mon:'time.test'},lists:{lights:[]}});assert.equal(O.model.entity('wake_mon'),'time.test');assert.equal(O.roles.get('thermostat'),null);});
test('no private device or personal literals in shipped JS',()=>{const files=[root+'/web/data.js',...fs.readdirSync(root+'/web/js').filter(f=>f.endsWith('.js')).map(f=>root+'/web/js/'+f)];const local=path.join(root,'.local/privacy-patterns.json');const banned=fs.existsSync(local)?new RegExp(JSON.parse(fs.readFileSync(local)).pattern):/(?!) /;for(const file of files)assert(!banned.test(fs.readFileSync(file,'utf8')),path.relative(root,file));});
console.log(count+' role checks passed; '+failures+' failed');process.exitCode=failures?1:0;
