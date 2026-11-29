// Real shared views/time/weather and background engine; no network or native controls.
const assert=require('node:assert/strict'),{screen,source}=require('./test-wake.cjs');let count=0;
async function test(name,fn){const s=screen({mode:'panel'});try{await fn(s);console.log('PASS',name);count++;}finally{s.stop();}}
(async()=>{
for(const demo of [false,true])await test((demo?'Demo':'House')+' Next has one time and atomic AM/PM',s=>{
 s.O.demo={active:demo};const e={id:'sync',title:'Team sync',start:s.O.nowMs()+3600000,end:s.O.nowMs()+5400000,state:'next'};
 s.O.data.agenda=()=>({today:[e],tomorrow:[],later:[],next:e,current:null});s.O.data.state.events=[e];s.O.data.state.calendar={available:true};s.O.space.launches=[];
 s.w.eval(source('js/views.js'));const host=s.w.document.createElement('div');host.innerHTML=s.O.views.tiles.hero.render();s.O.time.decorate(host);
 assert(host.querySelector('.far-summary .event-when .time-reading .time-period'));assert(host.querySelector('.event-in'));assert(!host.querySelector('.leave'));assert.equal(host.querySelectorAll('.event-when .time-reading').length,1);
 s.O.time.decorate(host);assert.equal(host.querySelectorAll('.event-when .time-reading').length,1);
});
for(const demo of [false,true])await test((demo?'Demo':'House')+' Due next keeps metadata phrases and atomic times inside complete rows',s=>{
 s.O.demo={active:demo};s.O.data.state.due=[{id:'books',title:'Library books due',at:s.O.nowMs()+3600000},{id:'water',title:'Pay water bill',at:s.O.nowMs()+7200000}];
 s.w.eval(source('js/views.js'));const host=s.w.document.createElement('div');host.innerHTML=s.O.views.tiles.due.render();s.O.time.decorate(host);
 assert.equal(host.querySelectorAll('.row.due').length,2);for(const row of host.querySelectorAll('.row.due')){assert(row.querySelector('.due-when .time-reading .time-period'));assert(row.querySelector('.due-in'));assert.equal(row.querySelectorAll('.time-reading').length,1);}
});
await test('Identical real weather sources collapse to one credit; mixed sources retain provenance',s=>{
 const w={source:'Open-Meteo',hours:[{}],high:80,feels:78,hoursSource:'Open-Meteo',dailySource:'Open-Meteo',feelsSource:'Open-Meteo'};
 assert.equal(s.O.weatherSource.credit(w),'Open-Meteo');w.source='AccuWeather';assert.match(s.O.weatherSource.credit(w),/^AccuWeather/);assert.match(s.O.weatherSource.credit(w),/Open-Meteo/);
});
await test('Demo weather has one sample label and no outbound AccuWeather action',s=>{
 s.O.demo={active:true};let calls=0;s.w.OmarchyNative={openAccuWeather(){calls++;}};assert.equal(s.O.weatherSource.credit({source:'Space Coast',hours:[{}],hoursSource:'Open-Meteo'}),'Sample data');assert.equal(s.O.weatherLink.button('demo-weather'),'');assert.equal(s.O.weatherLink.open(),false);assert.equal(calls,0);
});
await test('Demo paints an owned gradient and rejects later wallpaper selection',async s=>{
 s.O.demo={active:true};s.w.eval(source('backgrounds.js'));s.O.bg.start();assert.match(s.w.document.getElementById('bgA').style.backgroundImage,/radial-gradient/);assert(!s.w.document.getElementById('bgA').style.backgroundImage.includes('url('));assert.equal(s.O.bg.current,null);await s.O.bg.next({item:{id:'forbidden',src:'img/unlisted.jpg'}});assert.match(s.w.document.getElementById('bgA').style.backgroundImage,/radial-gradient/);assert.equal(s.O.bg.currentUrl,'');
});
await test('Projected opaque scene hint stays visible without a session refusal cache',async s=>{s.O.data.state.scenes=[{id:'scene.opaque',ha:true,name:'Sample scene',icon:'sun',tone:'blue',sub:'Scene',blocked:true,blockedReason:'Run this scene from Home Assistant'}];s.O.data.call=()=>Promise.reject(Object.assign(Error('Run this scene from Home Assistant'),{code:'policy_denied',reason:'scene_opaque'}));const b=s.w.document.createElement('button');b.dataset.act='scene';b.dataset.arg='scene.opaque';s.w.document.getElementById("stage").append(b);b.click();await new Promise(r=>setImmediate(r));assert(!('sceneErrors'in s.O.data.state));s.w.eval(source('js/views.js'));assert.match(s.O.views.tiles.scenes.render(),/Run this scene from Home Assistant/);});
await test('Canonical demo Comfort is configured',s=>{
 const fs=require('node:fs'),raw=JSON.parse(fs.readFileSync(require('node:path').resolve(__dirname,'../../../fixtures/demo-house/ha.json'))),states=Object.fromEntries(raw.states.map(x=>[x.entity_id,x]));
 s.w.eval(source('js/smart-comfort.js'));const value=s.O.smartComfort.read(states,true);assert.equal(value.available,true);assert.equal(value.statusLine,'Comfort · Day schedule');
});
await test('Countdown Scrub label has an explicit separator',s=>{assert(source('js/app.js').includes('Scrub · <small>Alarm off today</small>'));});
console.log(count+' demo polish checks passed');})().catch(e=>{console.error(e);process.exitCode=1;});
