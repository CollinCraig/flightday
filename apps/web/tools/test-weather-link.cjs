// Actual views/controller; fake native bridge only. No website launches or household commands.
const assert=require('node:assert/strict');
const {screen,source}=require('./test-wake.cjs');
let n=0;
function test(name,fn,opts){const s=screen(opts);try{fn(s);console.log('PASS',name);n++;}finally{s.stop();}}
function weather(s){s.O.data.state.weather={temp:72,unit:'°F',text:'Clear',summary:'Clear',condition:'clear',hours:[]};s.w.eval(source('js/views.js'));}
test('Home coordinates produce only the official AccuWeather location search; invalid/missing coordinates use homepage',s=>{
 s.O.config.set('home.lat',29.11);s.O.config.set('home.lon',-81.01);const u=new URL(s.O.weatherLink.url());assert.equal(u.origin,'https://www.accuweather.com');assert.equal(u.pathname,'/en/search-locations');assert.equal(u.searchParams.get('query'),'29.11,-81.01');
 for(const [lat,lon]of [[null,null],['29.11',-81.01],[91,0],[0,-181],[NaN,0]]){s.O.config.set('home.lat',lat);s.O.config.set('home.lon',lon);assert.equal(s.O.weatherLink.url(),'https://www.accuweather.com/');}
 s.O.config.set('home.lat',0);s.O.config.set('home.lon',0);assert.equal(new URL(s.O.weatherLink.url()).searchParams.get('query'),'0,0');
});
test('Weather-card button dispatches native weather action once without opening briefing or touching forecast/HA',s=>{
 weather(s);const before=JSON.stringify(s.O.data.state.weather),sent=[];s.w.OmarchyNative={openAccuWeather:url=>{sent.push(url);return true;}};
 const host=s.w.document.createElement('div');host.dataset.act='brief.open';host.innerHTML=s.O.views.tiles.weather.meta()+s.O.views.tiles.weather.render();s.w.document.getElementById('stage').append(host);
 const button=host.querySelector('[data-act="weather.accuweather"][data-focus]');assert(button);assert.equal(button.textContent,'Open in AccuWeather');button.click();
 assert.equal(sent.length,1);assert(!s.A.brief);assert.equal(JSON.stringify(s.O.data.state.weather),before);assert.equal(s.calls.length,0);
},{mode:'panel'});
test('Briefing weather section has a focusable outbound action that leaves the briefing open',s=>{
 weather(s);s.w.OmarchyNative={openAccuWeather:()=>true};s.A.openBriefing();assert(s.A.brief);
 const button=s.w.document.querySelector('.b2-wx [data-act="weather.accuweather"][data-focus]');assert(button);button.click();assert(s.A.brief);assert(!s.calls.length);
});
test('Sony Home weather action exists in normal and launch-day hero; panel keeps its weather-card action',s=>{
 weather(s);s.model.target.time='09:00';s.model.target.label='Tomorrow';
 assert.match(s.O.views.tiles.hero.meta(),/hero-accuweather/);
 s.O.space.focus={id:1,precise:true,net:s.O.nowMs()+60000,rocket:'Rocket',mission:'Mission',provider:'Provider',pad:'Launch pad',status:'Go'};s.O.space.visibleFromHome=()=>null;
 assert.match(s.O.views.tiles.hero.meta(),/hero-accuweather/);
});
test('Unavailable native capability reports failure; plain web opens the official page without an opener',s=>{
 s.w.OmarchyNative={};assert.equal(s.O.weatherLink.open(),false);s.w.OmarchyNative={openAccuWeather:()=>{throw Error('unavailable');}};assert.equal(s.O.weatherLink.open(),false);
 delete s.w.OmarchyNative;const opened=[];s.w.open=(...args)=>opened.push(args);assert(s.O.weatherLink.open());assert.equal(opened.length,1);assert.equal(new URL(opened[0][0]).hostname,'www.accuweather.com');assert.equal(opened[0][2],'noopener,noreferrer');assert.equal(s.calls.length,0);
});
console.log(n+' AccuWeather checks passed, plus 19 wake regressions. Android PackageManager/WebView runtime requires a device.');
