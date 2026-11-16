// Actual selection/provider/view logic. Network, transport and time are simulated; no HA/vendor calls.
const assert=require('node:assert/strict');const {screen,source}=require('./test-wake.cjs');let n=0;
async function test(name,fn){const s=screen();try{await fn(s);await new Promise(r=>setImmediate(r));console.log('PASS',name);n++;}finally{s.stop();}}
function fixture(s){const now=s.O.nowMs(),iso=new Date(now).toISOString();return {
 base:{temperatureUnit:'°F',at:now,temp:48,feels:45,unit:'°',condition:'rain',text:'Rain',summary:'Rain later',high:68,low:44,note:'Rain later',hours:[{t:now+3600000,temp:50,condition:'rain',pop:80}]},
 states:{'weather.demo_weather':{entity_id:'weather.demo_weather',state:'sunny',last_updated:iso,attributes:{temperature:56,apparent_temperature:61,temperature_unit:'°F',supported_features:3}},'sensor.demo_weather_realfeel_temperature':{state:'59.9',last_updated:iso,attributes:{unit_of_measurement:'°F'}}},
 forecasts:{hourly:{at:now,unit:'°F',rows:[{datetime:new Date(now+3600000).toISOString(),temperature:65,condition:'sunny',precipitation_probability:0}]},daily:{at:now,unit:'°F',rows:[{datetime:iso,temperature:72,templow:55,condition:'sunny'}]}},connected:true,now,units:'f'};}
function provider(s){const original=s.O.data;s.w.eval(source('data.js'));const P=s.O.data.providers.HomeAssistantProvider;s.O.data=original;const hub={state:{demo:{},weather:null},topics:[],emit(t){this.topics.push(t);}};const p=new P(hub);p.status.connected=true;return p;}
(async()=>{
 await test('Fresh HA current, RealFeel, hourly and daily replace fallback without leaking its rain summary',s=>{
  const f=fixture(s),before=JSON.stringify(f.base),w=s.O.weatherSource.select(f);assert.equal(w.source,'AccuWeather');assert.equal(w.temp,56);assert.equal(w.feels,60);assert.equal(w.feelsLabel,'RealFeel');assert.equal(w.condition,'clear');assert.equal(w.hours[0].temp,65);assert.equal(w.high,72);assert.equal(w.low,55);assert(!/Rain/.test(w.summary+w.note));assert.equal(s.O.weatherSource.credit(w),'AccuWeather');assert.equal(JSON.stringify(f.base),before);
 });
 await test('Unavailable, removed, invalid, stale and future-dated HA current all select independent Open-Meteo',s=>{
  const C=s.O.weatherSource;
  for(const change of [f=>delete f.states['weather.demo_weather'],f=>f.connected=false,f=>f.states['weather.demo_weather'].state='unavailable',f=>f.states['weather.demo_weather'].state='unknown',f=>f.states['weather.demo_weather'].attributes.temperature=null,f=>f.states['weather.demo_weather'].last_updated='invalid',f=>f.now+=C.currentAge,f=>f.states['weather.demo_weather'].last_updated=new Date(f.now+6*60000).toISOString()]){
   const f=fixture(s);change(f);const w=C.select(f);assert.equal(w.source,'Open-Meteo');assert.equal(w.temp,48);assert.equal(w.feelsLabel,'Feels like');assert(!C.credit(w).includes('AccuWeather'));
  }
 });
 await test('RealFeel sensor ages independently; fresh entity apparent temperature can supply it; fallback keeps honest label',s=>{
  const f=fixture(s),C=s.O.weatherSource;f.states['sensor.demo_weather_realfeel_temperature'].last_updated=new Date(f.now-C.currentAge).toISOString();assert.equal(C.select(f).feels,61);
  f.states['weather.demo_weather'].attributes.apparent_temperature=null;const w=C.select(f);assert.equal(w.feels,45);assert.equal(w.feelsLabel,'Feels like');assert.match(C.credit(w),/feels like: Open-Meteo/);
 });
 await test('Missing, expired, past or malformed forecasts fall back by section with explicit mixed credit',s=>{
  const C=s.O.weatherSource;
  for(const change of [f=>f.forecasts={},f=>{f.forecasts.hourly.at=f.forecasts.daily.at=f.now-C.forecastAge;},f=>{for(const c of Object.values(f.forecasts))c.rows=[null,{datetime:'bad',temperature:70,condition:'sunny'}];},f=>{for(const c of Object.values(f.forecasts))c.rows.forEach(r=>r.datetime=new Date(f.now-2*86400000).toISOString());}]){
   const f=fixture(s);change(f);const w=C.select(f);assert.equal(w.source,'AccuWeather');assert.equal(w.hours[0].temp,50);assert.equal(w.high,68);assert.match(C.credit(w),/hourly: Open-Meteo/);assert.match(C.credit(w),/high\/low: Open-Meteo/);
  }
 });
 await test('Celsius conversion covers sensor/current/forecasts; cached forecast units survive an HA unit change',s=>{
  const f=fixture(s);f.units='c';f.base.temperatureUnit='°C';const w=s.O.weatherSource.select(f);assert.equal(w.temp,13);assert.equal(w.feels,16);assert.equal(w.hours[0].temp,18);assert.equal(w.high,22);assert.equal(w.low,13);
  f.states['weather.demo_weather'].attributes.temperature_unit='°C';f.states['weather.demo_weather'].attributes.temperature=13;assert.equal(s.O.weatherSource.select(f).hours[0].temp,18);
 });
 await test('Identical forecast payloads never renew age on replay/reconnect; changed rows or units get a new timestamp',s=>{
  const C=s.O.weatherSource,rows=fixture(s).forecasts.hourly.rows,first=C.remember(null,rows,100,'°F');assert.equal(C.remember(first,rows,10000,'°F'),first);assert.equal(C.remember(first,[...rows,{...rows[0],temperature:99}],20000,'°F').at,20000);assert.equal(C.remember(first,rows,30000,'°C').unit,'°C');
 });
 await test('HA alone works while Open-Meteo loads; losing both produces no invented weather or temperature',s=>{
  const f=fixture(s);f.base=null;assert.equal(s.O.weatherSource.select(f).temp,56);f.connected=false;assert.equal(s.O.weatherSource.select(f),null);
  for(const value of [null,'',true,[],{},'unavailable','Infinity'])assert.equal(s.O.weatherSource.number(value),null);
 });
 await test('Other HA weather entities cannot win by ordering, and probability is never invented as zero',s=>{
  const f=fixture(s);delete f.states['weather.demo_weather'];f.states['weather.other']={state:'sunny',last_updated:new Date(f.now).toISOString(),attributes:{temperature:99,temperature_unit:'°F'}};assert.equal(s.O.weatherSource.select(f).temp,48);
  const g=fixture(s);delete g.forecasts.hourly.rows[0].precipitation_probability;assert.equal(s.O.weatherSource.select(g).hours[0].pop,null);
 });
 await test('Provider subscribes once per forecast type, only to the HA cache, and preserves replay age',s=>{
  const f=fixture(s),p=provider(s),sent=[];p.states=f.states;p.openMeteoWeather=f.base;p.send=(m,fn)=>{sent.push({m,fn});return Promise.resolve();};p.subscribeWeather();p.subscribeWeather();assert.equal(sent.length,2);assert(sent.every(x=>x.m.type==='weather/subscribe_forecast'&&x.m.entity_id==='weather.demo_weather'));
  for(const x of sent)x.fn({type:x.m.forecast_type,forecast:f.forecasts[x.m.forecast_type].rows});assert.equal(p.hub.state.weather.source,'AccuWeather');const at=p.weatherForecasts[s.O.weatherSource.entity].hourly.at;s.clock.tick(1000);sent[1].fn({type:'hourly',forecast:f.forecasts.hourly.rows});assert.equal(p.weatherForecasts[s.O.weatherSource.entity].hourly.at,at);
  p.status.connected=false;p.clearHouse();assert.equal(p.hub.state.weather.source,'Open-Meteo');
 });
 await test('A late Open-Meteo response updates the fallback cache without clobbering fresh HA weather',async s=>{
  const f=fixture(s),p=provider(s);p.states=f.states;p.weatherForecasts=f.forecasts;p.loadAlerts=()=>{};s.O.config.set('home.lat',29);s.O.config.set('home.lon',-81);
  const iso=new Date(f.now).toISOString();s.O.net.json=async()=>({data:{current:{temperature_2m:48,apparent_temperature:45,weather_code:61,is_day:1},hourly:{time:[iso],temperature_2m:[50],precipitation_probability:[80],weather_code:[61]},daily:{temperature_2m_max:[68],temperature_2m_min:[44],sunrise:[iso],sunset:[iso]}},stale:false});
  await p.loadWeather();assert.equal(p.openMeteoWeather.temp,48);assert.equal(p.hub.state.weather.temp,56);assert.equal(p.hub.state.weather.feelsLabel,'RealFeel');
 });
 await test('Minute timer expires HA without any entity event, preserving automatic post-trial fallback',s=>{
  s.O.config.set('ha.url','http://ha.test');const p=provider(s),f=fixture(s);p.loadCalendar=()=>{};p.loadWeather=()=>{};p.connect=()=>{p.status.connected=true;};p.start();p.states=f.states;p.openMeteoWeather=f.base;p.weatherForecasts=f.forecasts;p.publishWeather();assert.equal(p.hub.state.weather.source,'AccuWeather');s.clock.tick(s.O.weatherSource.currentAge);assert.equal(p.hub.state.weather.source,'Open-Meteo');p.stop();
 });
 await test('Home and briefing show RealFeel and source credit, then remove RealFeel when fallback is selected',s=>{
  const f=fixture(s);s.O.data.state.weather=s.O.weatherSource.select(f);s.w.eval(source('js/views.js'));assert.match(s.O.views.tiles.weather.render(),/RealFeel 60/);assert.match(s.O.views.tiles.weather.meta(),/AccuWeather/);
  // Keep the app's other areas stubbed; the weather views and briefing renderer stay real.
  s.O.views.update=()=>{};s.O.views.renderTile=()=>{};
  s.A.openBriefing();assert.match(s.w.document.querySelector('.b2-wx').textContent,/RealFeel 60/);assert.match(s.w.document.querySelector('.b2-wx .wx-source').textContent,/AccuWeather/);
  f.connected=false;s.O.data.state.weather=s.O.weatherSource.select(f);s.O.data.emit('weather');assert(!s.w.document.querySelector('.b2-wx').textContent.includes('RealFeel'));assert.match(s.w.document.querySelector('.b2-wx .wx-source').textContent,/Open-Meteo/);
 });
 function addApple(f){f.states['weather.demo_apple_weather']={state:'cloudy',last_updated:new Date(f.now).toISOString(),attributes:{temperature:63,apparent_temperature:62,temperature_unit:'°F',supported_features:3}};f.forecasts={'weather.demo_weather':f.forecasts,'weather.demo_apple_weather':{hourly:{at:f.now,unit:'°F',rows:[{datetime:new Date(f.now+3600000).toISOString(),temperature:66,condition:'cloudy'}]},daily:{at:f.now,unit:'°F',rows:[{datetime:new Date(f.now).toISOString(),temperature:75,templow:53,condition:'cloudy'}]}}};}
 await test('AccuWeather → Apple Weather → Open-Meteo selects each fresh source and never carries RealFeel across fallback',s=>{const f=fixture(s),C=s.O.weatherSource;addApple(f);assert.equal(C.select(f).source,'AccuWeather');f.states['weather.demo_weather'].state='unavailable';let w=C.select(f);assert.equal(w.source,'Apple Weather');assert.equal(w.temp,63);assert.equal(w.feelsLabel,'Feels like');assert.equal(w.hoursSource,'Apple Weather');assert.equal(w.high,75);assert(C.usesApple(w));f.states['weather.demo_apple_weather'].last_updated=new Date(f.now-C.currentAge).toISOString();w=C.select(f);assert.equal(w.source,'Open-Meteo');assert.equal(w.temp,48);assert(!C.usesApple(w));});
 await test('Missing AccuWeather sections independently use fresh Apple data with explicit mixed credits',s=>{const f=fixture(s),C=s.O.weatherSource;addApple(f);f.forecasts['weather.demo_weather']={};f.states['weather.demo_weather'].attributes.apparent_temperature=null;delete f.states['sensor.demo_weather_realfeel_temperature'];const w=C.select(f);assert.equal(w.source,'AccuWeather');assert.equal(w.hoursSource,'Apple Weather');assert.equal(w.dailySource,'Apple Weather');assert.equal(w.feelsSource,'Apple Weather');assert.equal(w.feelsLabel,'Feels like');assert.match(C.credit(w),/hourly: Apple Weather/);assert.match(s.O.rainNowcast.credit(w),/apple-weather-light.png/);});
 await test('Apple weather credits remain when nowcast is unavailable, including bedroom-night forecast attribution',s=>{const f=fixture(s);addApple(f);delete f.states['weather.demo_weather'];const w=s.O.weatherSource.select(f);s.O.config.set('room','bedroom');s.model.sleeping=true;assert.match(s.O.rainNowcast.credit(w),/>Forecast<.*apple-weather-light.png/);assert.match(s.O.rainNowcast.credit(w),/weatherkit.apple.com/);assert(!s.O.rainNowcast.credit(w).includes('Next-hour rain'));});
 await test('Provider subscribes separately per entity/type and preserves each cache across replay',s=>{const f=fixture(s),p=provider(s),sent=[];addApple(f);p.states=f.states;p.send=(m,fn)=>{sent.push({m,fn});return Promise.resolve();};p.subscribeWeather();p.subscribeWeather();assert.equal(sent.length,4);for(const x of sent)x.fn({type:x.m.forecast_type,forecast:f.forecasts[x.m.entity_id][x.m.forecast_type].rows});const old=p.weatherForecasts['weather.demo_apple_weather'].hourly.at;s.clock.tick(1000);const x=sent.find(x=>x.m.entity_id==='weather.demo_apple_weather'&&x.m.forecast_type==='hourly');x.fn({type:'hourly',forecast:f.forecasts[x.m.entity_id].hourly.rows});assert.equal(p.weatherForecasts[x.m.entity_id].hourly.at,old);assert.equal(p.weatherForecasts['weather.demo_weather'].hourly.rows[0].temperature,65);});
 await test('Apple forecast expiry, disconnection and unit conversion use the same independent freshness rules',s=>{const f=fixture(s),C=s.O.weatherSource;addApple(f);delete f.states['weather.demo_weather'];f.units='c';f.base=null;assert.equal(C.select(f).temp,17);assert.equal(C.select(f).hours[0].temp,19);f.forecasts['weather.demo_apple_weather'].hourly.at=f.now-C.forecastAge;assert.equal(C.select(f).hours.length,0);f.connected=false;assert.equal(C.select(f),null);});
 console.log(n+' optional HA weather checks passed, plus 19 wake regressions. No vendor/network/household calls.');
})().catch(e=>{console.error(e);process.exitCode=1;});
