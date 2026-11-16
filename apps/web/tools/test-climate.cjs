/* Real model/provider/view code; mocked transport only. Never changes household climate. */
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {screen,source}=require('./test-wake.cjs');
const fixture=(over={})=>({
 'climate.demo_thermostat':{entity_id:'climate.demo_thermostat',state:'off',attributes:{hvac_modes:['off','heat','cool'],current_temperature:72,temperature:null,temperature_unit:'°F',min_temp:45,max_temp:95,hvac_action:'idle'},last_updated:'2026-11-14T12:00:00Z'},
 'sensor.demo_indoor_temperature':{state:'71.6',attributes:{unit_of_measurement:'°F'}},
 ...Object.fromEntries(['night','wake','day'].map(p=>['input_number.'+p+'_temperature',{state:p==='day'?'73':'70',attributes:{min:p==='day'?60:50,max:p==='day'?80:90,step:1}}])), 'input_boolean.comfort_schedule_enabled':{state:'on'},'input_datetime.day_temperature_time':{state:'11:00:00'},...over});
let n=0;
async function test(name,fn){const s=screen();s.w.eval(source('js/climate.js'));try{await fn(s);n++;console.log('PASS',name);}finally{s.stop();}}
(async()=>{
 await test('Off has no invented setpoint, real current temperature/action; only Off/Heat/Cool',s=>{
  const c=s.O.climate.read(fixture(),true,'°F');assert.equal(c.target,null);assert.equal(c.current,72);assert.equal(c.action,'idle');assert.deepEqual(Array.from(c.modes),['off','heat','cool']);assert(c.comfort.enabled&&c.comfort.ready);assert.equal(c.comfort.dayTime,'11:00');assert.equal(c.night.temperatureF,70);
 });
 await test('Temperature fallback converts source units; display conversion preserves native writes',s=>{
  const states=fixture(),a=states[s.O.climate.entity].attributes;states[s.O.climate.entity].state='heat';a.current_temperature=null;a.temperature_unit='°C';a.temperature=21;a.min_temp=5;a.max_temp=35;a.target_temp_step=.5;
  const c=s.O.climate.read(states,true,'°C');assert(Math.abs(c.current-22)<.01);assert.equal(s.O.climate.command('climate.step',{delta:1},c).service_data.temperature,21.5);assert.equal(s.O.climate.fmt(s.O.climate.convert(70,'°F','°C'),'°C'),'21.1°C');
 });
 await test('Setpoint respects reported bounds and step, and rejects missing/offline values',s=>{
  const C=s.O.climate,c=C.read(fixture(),true);assert.throws(()=>C.command('climate.step',{delta:1},c));
  c.target=94;c.step=1;assert.throws(()=>C.command('climate.step',{delta:1},c));c.mode='heat';assert.equal(C.command('climate.step',{delta:1},c).service_data.temperature,95);c.target=95;assert.throws(()=>C.command('climate.step',{delta:1},c));c.available=false;assert.throws(()=>C.command('climate.mode',{mode:'cool'},c));
 });
 await test('Comfort switch and Night/Wake/Day edits write only exact shared helpers within their actual bounds',s=>{
  const C=s.O.climate,c=C.read(fixture(),true);
  const on=C.command('climate.comfort.enabled',{enabled:false},c);assert.equal(on.target.entity_id,'input_boolean.comfort_schedule_enabled');assert.equal(on.service,'turn_off');
  for(const period of ['night','wake','day']){const cmd=C.command('climate.'+period+'.step',{delta:1},c);assert.equal(cmd.domain,'input_number');assert.equal(cmd.target.entity_id,'input_number.'+period+'_temperature');assert.equal(cmd.service_data.value,period==='day'?74:71);}
  assert.throws(()=>C.command('climate.night.enabled',{enabled:true},c));assert.throws(()=>C.command('climate.wake.enabled',{enabled:true},c));
  c.day.temperatureF=80;assert.throws(()=>C.command('climate.day.step',{delta:1},c));assert.equal(C.command('climate.day.time',{delta:15},c).service_data.time,'11:15:00');c.comfort.dayTime='00:00';assert.equal(C.command('climate.day.time',{delta:-15},c).service_data.time,'23:45:00');
 });
 await test('Unavailable bounds and duplicate temperature helpers never enable invented edits',s=>{
  const C=s.O.climate,st=fixture();delete st['input_number.day_temperature'].attributes.min;st['input_number.night_temperature_2']={state:'55',attributes:{min:40,max:100,step:1}};const c=C.read(st,true);assert(!c.day.ready);assert.equal(c.night.temperatureF,70);assert.throws(()=>C.command('climate.day.step',{delta:1},c));assert.equal(C.read(st,false).comfort.ready,false);
 });
 await test('No unsupported modes or fan control; unavailable helpers stay locked',s=>{
  const C=s.O.climate,c=C.read({},false);assert(!c.available&&!c.night.ready);assert.throws(()=>C.command('climate.night.enabled',{enabled:true},c));
  const live=C.read(fixture(),true);for(const mode of ['auto','heat_cool','fan_only'])assert.throws(()=>C.command('climate.mode',{mode},live));
 });
 await test('Provider sends exact climate/helper payloads, propagates failures and never optimistically changes state',async s=>{
  s.w.eval(source('data.js'));const P=s.O.data.providers.HomeAssistantProvider,p=Object.create(P.prototype),sent=[];
  p.states=fixture();p.status={connected:true};p.hub={state:{}};p.send=m=>{sent.push(m);return Promise.resolve();};
  await p.call('climate.mode',{mode:'cool'});assert.equal(sent[0].service_data.hvac_mode,'cool');assert.equal(sent[0].target.entity_id,s.O.climate.entity);assert.equal(p.states[s.O.climate.entity].state,'off');
  await p.call('climate.night.step',{delta:-1});assert.equal(sent[1].domain,'input_number');assert.equal(sent[1].service_data.value,69);
  p.send=()=>Promise.reject(Error('refused'));await assert.rejects(p.call('climate.mode',{mode:'heat'}),/refused/);
  p.status.connected=false;await assert.rejects(p.call('climate.mode',{mode:'off'}),/offline/);
 });
 await test('Real House/Home and Night views show honest Off state and focusable mode controls',s=>{
  s.O.data.state.climate=s.O.climate.read(fixture(),true);s.w.eval(source('js/views.js'));
  const host=s.w.document.createElement('div');host.innerHTML=s.O.views.tiles.thermostat.render();
  assert.equal(host.querySelector('[data-fid="climate-minus"]').disabled,true);assert.equal(host.querySelector('[data-fid="climate-plus"]').disabled,true);
  for(const mode of ['off','heat','cool'])assert(host.querySelector('[data-fid="climate-mode-'+mode+'"][data-focus]'));
  assert.match(host.textContent,/72°F/);assert.match(host.textContent,/Choose Heat or Cool/);assert(!/fan control/i.test(host.textContent));
  assert.match(s.O.views.climateGlance(),/Inside <b>72°F<\/b> · Off · Idle/);
  const rows=s.O.views.climateRoutines('test');assert.match(rows,/Night temperature/);assert.match(rows,/Wake temperature/);assert.match(rows,/Day temperature/);assert.match(rows,/Comfort schedule/);assert.match(rows,/Changes to the active period apply now/);assert(!rows.includes(' · Cool · '));assert.equal((rows.match(/70°F/g)||[]).length,2);
 });
 await test('Comfort migration preserves all other wake steps and removes superseded forced-Cool blocks',()=>{
  // The migration's input is the frozen climate-stage snapshot, not today's evolving wake scripts.
  const original=JSON.parse(fs.readFileSync(path.join(__dirname,'../ha/climate/scripts.json'))),migrated=JSON.parse(fs.readFileSync(path.join(__dirname,'../ha/comfort/migrated-scripts.json')));
  for(const id of ['goodnight','launch_alarm']){const expected=structuredClone(original[id]);expected.sequence=expected.sequence.filter(step=>!['Optional night temperature','Optional wake temperature'].includes(step.alias));const actual=structuredClone(migrated[id]);
   // FD-H renamed the live/source display description after this historical migration snapshot.
   // Normalize only the product words; every action, field and other description character still compares.
   for(const script of [expected,actual])if(script.description)script.description=script.description.replaceAll('Omarchy Wall','Flight Day');
   assert.deepEqual(actual,expected);}
  const comfort=JSON.parse(fs.readFileSync(path.join(__dirname,'../ha/comfort/scripts.json')));assert(!JSON.stringify(comfort).includes('color_temp'));assert(!JSON.stringify(comfort).includes('light.turn_on'));
 });
 await test('App light-on uses the warmest supported temperature; plugs receive no colour fields',s=>{
  s.w.eval(source('data.js'));const P=s.O.data.providers.HomeAssistantProvider,p=Object.create(P.prototype),calls=[];
  p.states={'light.kitchen':{entity_id:'light.kitchen',attributes:{supported_color_modes:['color_temp'],min_color_temp_kelvin:2000}},'switch.plug':{entity_id:'switch.plug',attributes:{}}};
  p.svc=(...args)=>{calls.push(args);return true;};p.turnLightOn('light.kitchen');p.turnLightOn('switch.plug');assert.equal(calls[0][3].color_temp_kelvin,2000);assert.equal(calls[1].length,3);assert.equal(calls[1][0],'homeassistant');
 });
 await test('Generated wake requests stay warm; Scrub cannot replay a cooler scene or snapshot',async()=>{
  const {withWarmLights}=await import('./warm-lights.mjs'),scripts=JSON.parse(fs.readFileSync(path.join(__dirname,'../ha/wake-v2/scripts.json')));
  assert.deepEqual(withWarmLights(scripts),scripts);const calls=[];
  function scan(o){if(!o||typeof o!=='object')return;if(o.action==='light.turn_on'&&o.data?.color_temp_kelvin!==undefined)assert.equal(o.data.color_temp_kelvin,2200);if(o.action==='scene.turn_on')assert.notEqual(o.target?.entity_id,'scene.launch_pre');if(o.to_kelvin&&typeof o.to_kelvin!=='object')assert.equal(o.to_kelvin,2200);Object.values(o).forEach(scan);}scan(scripts);
  const ramp=scripts.launch_lights;assert.equal(ramp.sequence[1].repeat.sequence[1].repeat.sequence[0].data.color_temp_kelvin,2200);
 });
 console.log(n+' thermostat/warm-light checks passed (plus the 19 wake regressions). No live thermostat commands.');
})().catch(e=>{console.error(e);process.exitCode=1;});
