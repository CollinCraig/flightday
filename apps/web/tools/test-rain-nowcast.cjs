// Actual adapter/provider/presenter. Fake time/network only; no house or vendor calls.
const assert=require('node:assert/strict');const {screen,source}=require('./test-wake.cjs');let count=0;
const NOW=Date.parse('2026-11-14T10:45:00-05:00'),M=60000;
async function test(name,fn,opts={}){const s=screen({now:NOW,...opts});try{await fn(s);await new Promise(r=>setImmediate(r));console.log('PASS',name);count++;}finally{s.stop();}}
function response(amounts,{now=NOW,probability}={}){return {utc_offset_seconds:-18000,minutely_15_units:{precipitation:'mm'},minutely_15:{time:amounts.map((_,i)=>(now+(i+1)*15*M)/1000),precipitation:amounts,...(probability?{precipitation_probability:probability}:{})}};}
function rain(s,amounts,options={}){return s.O.rainNowcast.adapters.openMeteo.fromResponse(response(amounts,options),{fetchedAt:s.O.nowMs()});}
function model(s,amounts){return {temp:60,unit:'°',high:68,low:50,source:'AccuWeather',condition:'clear',text:'Sunny',summary:'Sunny today, 68°',hours:[],night:false,nowcast:rain(s,amounts)};}
function provider(s){const old=s.O.data;s.w.eval(source('data.js'));const P=s.O.data.providers.HomeAssistantProvider;s.O.data=old;const p=new P({state:{demo:{},weather:null},topics:[],emit(t){this.topics.push(t);}});p.status.connected=true;p.states['zone.home']={entity_id:'zone.home',state:'0',attributes:{latitude:29,longitude:-81}};p.loadAlerts=()=>{};s.O.config.set('home.lat',29);s.O.config.set('home.lon',-81);return p;}
function fullResponse(amounts){return {...response(amounts),current:{temperature_2m:60,apparent_temperature:58,weather_code:0,is_day:1},hourly:{time:[NOW/1000+3600],temperature_2m:[62],precipitation_probability:[40],weather_code:[0]},daily:{temperature_2m_max:[68],temperature_2m_min:[50],sunrise:[NOW/1000-3600],sunset:[NOW/1000+3600]}};}
(async()=>{
 await test('Future onset and light/moderate/heavy thresholds use interval start, not endpoint',s=>{
  for(const [amount,intensity]of [[.1,'light'],[.99,'light'],[1,'moderate'],[4,'moderate'],[4.01,'heavy']])assert.equal(s.O.rainNowcast.summary(rain(s,[0,amount,0])),'Rain starting ~11:00 AM · '+intensity);
 });
 await test('Ongoing rain reports observed dry endpoint; countdown moves with time',s=>{
  const f=rain(s,[.3,.4,0,0]);assert.equal(s.O.rainNowcast.summary(f),'Rain for the next 30 min, ending ~11:15 AM');assert.equal(s.O.rainNowcast.summary(f,NOW+7*M),'Rain for the next 23 min, ending ~11:15 AM');
 });
 await test('Dry two-hour horizon and high probability without measured precipitation show no line',s=>{
  assert.equal(s.O.rainNowcast.summary(rain(s,Array(12).fill(0),{probability:Array(12).fill(99)})),'No rain in the next hour');assert.equal(s.O.rainNowcast.summary(rain(s,Array(12).fill(.09))),'No rain in the next hour');
 });
 await test('Open-ended or short coverage hides the hint to keep the exact permitted text; observed dry at exactly +2h is valid',s=>{
  assert.equal(s.O.rainNowcast.summary(rain(s,Array(12).fill(.3))),null);assert.equal(s.O.rainNowcast.summary(rain(s,[.3,.3])),null);assert.equal(s.O.rainNowcast.summary(rain(s,[...Array(8).fill(.3),0])),'Rain for the next 120 min, ending ~12:45 PM');
 });
 await test('A missing interval is unknown, not dry; onset after a gap is suppressed',s=>{
  assert.equal(s.O.rainNowcast.summary(rain(s,[.3,null,0])),null);assert.equal(s.O.rainNowcast.summary(rain(s,[0,null,.3])),null);assert.equal(s.O.rainNowcast.summary(rain(s,[null,.3,0])),null);
 });
 await test('Stale, expired, malformed and incompatible-unit data never masquerade as dry/live nowcast',s=>{
  const N=s.O.rainNowcast,f=rain(s,[0,.3,0]);assert.equal(N.summary({...f,fetchedAt:NOW-N.maxAge}),null);assert.equal(N.summary({...f,fetchedAt:NOW+6*M}),null);assert.equal(N.adapters.openMeteo.fromResponse(response([0,.3]),{stale:true}),null);assert.equal(N.adapters.openMeteo.fromResponse({minutely_15:{time:[NOW],precipitation:[null]}}),null);const d=response([0,.3]);d.minutely_15_units.precipitation='inch';assert.equal(N.adapters.openMeteo.fromResponse(d),null);
 });
 await test('Unix, UTC and offset-free local timestamps normalize consistently; probability remains optional',s=>{
  const N=s.O.rainNowcast;assert.equal(N.timestamp('2026-11-14T11:00',-18000),Date.parse('2026-11-14T16:00:00Z'));assert.equal(N.timestamp('2026-11-14T16:00:00Z',-18000),Date.parse('2026-11-14T16:00:00Z'));
  assert.equal(rain(s,[.3]).points[0].probability,null);assert.equal(rain(s,[.3],{probability:[35]}).points[0].probability,35);
 });
 await test('Future one-minute provider can use the same presenter without 15-minute assumptions',s=>{
  const points=Array.from({length:40},(_,i)=>({start:NOW+i*M,end:NOW+(i+1)*M,wet:i<30,intensity:'light'}));assert.equal(s.O.rainNowcast.summary({source:'wallhub WeatherKit',resolutionMinutes:1,fetchedAt:NOW,points}),'Rain for the next 30 min, ending ~11:15 AM');
 });
 await test('Bedroom night hides the line; daytime bedroom and nighttime living room retain it',s=>{
  const w=model(s,[0,.3,0]);s.O.config.set('room','bedroom');assert(s.O.rainNowcast.visible(w));s.A.night={};assert.equal(s.O.rainNowcast.visible(w),null);s.A.night=null;s.model.sleeping=true;assert.equal(s.O.rainNowcast.visible(w),null);s.model.sleeping=false;w.night=true;assert.equal(s.O.rainNowcast.visible(w),null);s.O.config.set('room','living room');assert(s.O.rainNowcast.visible(w));
 });
 await test('Bedroom darkness uses sun times and a clock fallback without requiring sleep mode',s=>{
  const w=model(s,[0,.3,0]);w.nowcast={...w.nowcast,fetchedAt:NOW+12*3600000,points:w.nowcast.points.map(p=>({...p,start:p.start+12*3600000,end:p.end+12*3600000}))};s.clock.setSystemTime(NOW+12*3600000);s.O.config.set('room','bedroom');assert.equal(s.O.rainNowcast.visible(w),null);s.O.config.set('room','living room');assert(s.O.rainNowcast.visible(w));
 });
 await test('Open-Meteo fetch combines weather and minutely data in one request, preserving cached-response age',async s=>{
  const p=provider(s),urls=[];s.O.net.json=async(u,ttl)=>{urls.push(u);assert.equal(ttl,900);return {data:fullResponse([0,.3,0]),ageSec:60};};await p.loadWeather();assert.equal(urls.length,1);const u=new URL(urls[0]);assert.equal(u.searchParams.get('minutely_15'),'precipitation,precipitation_probability');assert(u.searchParams.has('current'));assert(u.searchParams.has('hourly'));assert.equal(u.searchParams.get('timeformat'),'unixtime');assert.equal(p.hub.state.weather.rainSoon,'Rain starting ~11:00 AM · light');assert.equal(p.rainForecast.fetchedAt,NOW-60000);assert.equal(p.hub.state.weather.hours[0].t,NOW+3600000);
 });
 await test('Unsupported probability retries precipitation-only once and remembers it for later refreshes',async s=>{
  const p=provider(s),urls=[];s.O.net.json=async u=>{urls.push(u);if(urls.length===1)throw Error('feed 400');return {data:fullResponse([0,.3,0])};};await p.loadWeather();await p.loadWeather();assert.equal(urls.length,3);assert(urls[0].includes('precipitation_probability&'));assert(!urls.slice(1).some(u=>new URL(u).searchParams.get('minutely_15').includes('probability')));assert.equal(p.hub.state.weather.temp,60);
 });
 await test('Nowcast remains independent of HA AccuWeather and is removed after a home-location change',async s=>{
  const p=provider(s);p.rainLocation=p.weatherLocationKey();p.rainForecast=rain(s,[0,.3,0]);p.openMeteoWeather={...model(s,[]),nowcast:undefined};p.publishWeather();assert(p.hub.state.weather.rainSoon);s.O.config.set('home.lat',30);p.publishWeather();assert(p.hub.state.weather.rainSoon);p.states['zone.home'].attributes.latitude=30;p.publishWeather();assert.equal(p.hub.state.weather.rainSoon,null);
 });
 await test('Exact zone.home coordinates win over manual settings; missing/invalid zone never produces a nowcast',async s=>{
  const p=provider(s),urls=[];s.O.config.set('home.lat',40);s.O.config.set('home.lon',-70);s.O.config.set('home.source','manual');p.states['zone.home'].attributes={latitude:29.123456,longitude:-81.234567};
  s.O.net.json=async u=>{urls.push(new URL(u));return {data:fullResponse([0,.3,0])};};await p.loadWeather();assert.equal(urls[0].searchParams.get('latitude'),'29.123456');assert.equal(urls[0].searchParams.get('longitude'),'-81.234567');assert(p.hub.state.weather.rainSoon);
  delete p.states['zone.home'];await p.loadWeather();assert(!urls[1].searchParams.has('minutely_15'));assert.equal(p.hub.state.weather.nowcast,null);
  p.states['zone.home']={attributes:{latitude:NaN,longitude:-81}};await p.loadWeather();assert(!urls[2].searchParams.has('minutely_15'));assert.equal(p.hub.state.weather.nowcast,null);
 });
 await test('A response for a previous zone is ignored after zone.home changes',async s=>{
  const p=provider(s);let finish;s.O.net.json=()=>new Promise(resolve=>{finish=resolve;});const pending=p.loadWeather();p.states['zone.home'].attributes.latitude=30;finish({data:fullResponse([0,.3,0])});await pending;assert.equal(p.rainForecast,null);assert.equal(p.hub.state.weather,null);
 });
 await test('Weather card and briefing header show one summary, with no duplicated alarm row',s=>{
  s.O.data.state.weather=model(s,[0,.3,0]);s.w.eval(source('js/views.js'));assert.match(s.O.views.tiles.weather.render(),/Rain starting ~11:00/);s.A.alarm={state:'ringing',alarm_id:'rain-test',launch_at:new Date(NOW).toISOString(),deadline:new Date(NOW+1800000).toISOString(),crew:'both',test:true};s.A.wakeUp();assert.equal(s.w.document.querySelectorAll('.b2-head [data-act="alarm.snooze"]').length,1);assert(s.w.document.getElementById('alarmControls').hidden);assert.equal(s.w.document.querySelectorAll('.b2-head .rain-soon').length,1);assert.match(s.w.document.querySelector('.b2-head .rain-soon').textContent,/Rain starting ~11:00/);assert.equal(s.w.document.querySelectorAll('.b2-wx .rain-soon').length,0);
 });
 await test('Ambient weather sentence includes rain soon and suppresses it during bedroom night',s=>{
  s.O.data.state.weather=model(s,[0,.3,0]);s.A.enterAmbient('manual');assert(s.A.ambient);assert.match(s.w.document.getElementById('ambient').textContent,/Rain starting ~11:00/);
  s.O.config.set('room','bedroom');s.model.sleeping=true;s.O.data.emit('weather');assert(!s.w.document.getElementById('ambient').textContent.includes('Rain starting'));
 });
 console.log(count+' rain-nowcast checks passed, plus 19 wake regressions. No network/HA/device actions.');
})().catch(e=>{console.error(e);process.exitCode=1;});
