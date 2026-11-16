// Current UI contracts with mocked transport only: no network, hardware or house services.
const assert=require('node:assert/strict');const {screen,source,launch}=require('./test-wake.cjs');let count=0;
function test(name,fn,options){const s=screen(options);try{fn(s);count++;console.log('PASS',name);}finally{s.stop();}}
function settings(s){s.w.document.querySelector('[data-act="settings"]').click();return s.w.document.getElementById('settings');}
function views(s){Object.assign(s.model.target,{time:'09:00',label:'Tomorrow',key:'sunday',crew:'both',upBy:'00:00'});s.w.eval(source('js/views.js'));s.O.space.updated={};s.O.space.stale={};s.O.space.error={};s.O.space.via={};s.O.space.visibleFromHome=()=>null;}
test('TV groups navigate list → detail → list → close without trapping the remote',s=>{
 const el=settings(s),nav=el.querySelector('[data-fid="settings-group-screens"]');assert(nav);assert.equal(el.querySelectorAll('[data-settings-group]:not([hidden])').length,1);
 s.O.focus.focus(nav);s.key('ArrowDown');assert.equal(s.w.document.activeElement.dataset.fid,'settings-group-about');assert.equal(s.A.settingsGroup,'about');
 s.key('ArrowRight');assert(el.querySelector('[data-settings-group="about"]').contains(s.w.document.activeElement));
 s.key('Escape');assert.equal(s.w.document.activeElement.dataset.fid,'settings-group-about');assert(s.A.settings);s.key('Escape');assert(!s.A.settings);settings(s);assert(!s.w.document.activeElement.closest('[hidden]'));assert(s.O.focus.current());assert.equal(s.calls.length,0);
});
test('Direct Settings links reveal their group and keep credential focus',s=>{
 const b=s.w.document.createElement('button');b.dataset.act='settings.field';b.dataset.arg='ha.token';s.w.document.getElementById('stage').append(b);b.click();
 assert.equal(s.A.settingsGroup,'home-assistant');assert.equal(s.w.document.activeElement.dataset.cfg,'ha.token');assert(!s.w.document.activeElement.closest('[hidden]'));assert.equal(s.calls.length,0);
});
test('Panel retains touch Settings and safe groups; no TV sidebar',s=>{const el=settings(s);assert(!el.querySelector('.settings-browser'));assert(el.querySelector('.mcols'));assert.equal(el.querySelectorAll('[data-settings-group][hidden]').length,0);},{mode:'panel'});
test('A live rerender that removes the focused control chooses a remaining control',s=>{
 const box=s.w.document.createElement('div');box.innerHTML='<button data-focus data-fid="old">Old</button>';s.w.document.getElementById('v-home').append(box);s.O.focus.focus(box.firstChild);
 s.O.focus.preserve(box,()=>box.innerHTML='<button data-focus data-fid="remaining">Remaining</button>');assert.equal(s.w.document.activeElement.dataset.fid,'remaining');
});
test('NWS alerts expire honestly and visible launches require a real visibility result',s=>{
 views(s);const now=s.O.nowMs();s.O.data.state.weather={alert:{event:'Storm warning',headline:'NWS warning',severity:'Severe',ends:now+60000}};s.O.space.launches=[{id:'real',rocket:'Real mission',net:now+120000,precise:true,status:'Go'}];
 assert.equal(s.O.views.alerts().length,1);s.O.space.visibleFromHome=()=>({compass:'NE'});assert.equal(s.O.views.alerts().length,2);assert.match(s.O.views.alerts()[1].sub,/7:02 AM/);
 s.clock.tick(60001);assert(!s.O.views.alerts().some(a=>a.title==='Storm warning'));s.O.space.launches[0].status='Hold';assert(!s.O.views.alerts().length);
});
test('Sony Home really includes alerts, then removes the row when none remain',s=>{
 views(s);s.O.usage.source='none';s.O.data.state.weather={alert:{event:'NWS warning',severity:'Severe',ends:s.O.nowMs()+10000}};s.O.views.build();let home=s.w.document.getElementById('v-home');assert(home.querySelector('[data-tile="alerts"]'));assert(home.classList.contains('has-alerts'));
 s.O.data.state.weather=null;s.O.views.syncLayouts();assert(!home.querySelector('[data-tile="alerts"]'));assert(!home.classList.contains('has-alerts'));
});
test('Missing artwork is quiet; a TV app icon is never promoted into a banner',s=>{
 views(s);s.O.data.has=()=>true;s.O.data.state.nowPlaying={state:'playing',title:'Real item',volume:10};assert.match(s.O.views.tiles.playing.render(),/art placeholder/);assert(!s.O.views.tiles.playing.render().includes('<i></i>'));
 s.A.tvList={apps:[{pkg:'real.app',cls:'Main',label:'Real app',banner:false}],inputs:[],atv:[]};const html=s.O.views.tiles.apps.render();assert(html.includes('Real app'));assert(!html.includes('<img'));
 s.A.tvList.apps[0].banner=true;assert(s.O.views.tiles.apps.render().includes('/net/appbanner?pkg=real.app'));
});
test('Dawn detail is static and HUD countdowns keep compact duration formats',s=>{
 launch(s);assert(s.w.document.querySelectorAll('.dw-detail').length===2);assert.equal(s.O.fmt.count(-6000),'T+06');assert.equal(s.O.fmt.count(-72000),'T+1:12');assert.equal(s.calls.length,0);
});
test('Retained source data gets a 12h as-of stamp; recovery clears stale state',s=>{
 views(s);s.O.data.status.at=s.O.nowMs()-5*60000;s.O.data.status.connected=false;s.O.data.has=k=>k==='lights';s.O.data.state.lights=[{id:'real',name:'Real light',on:false}];s.O.views.build();const el=s.w.document.querySelector('[data-tile="lights"]');assert(el.classList.contains('stale'));assert.match(el.querySelector('.asof').textContent,/6:55 AM/);
 s.O.data.status.connected=true;s.O.views.refreshStale();assert(!el.classList.contains('stale'));assert(!el.querySelector('.asof'));
});
test('A passed NET is not called flight; missing pad forecast gets honest copy',s=>{
 s.O.space.visibleFromHome=()=>null;s.O.vehicle=()=>'';s.O.padLine=()=>'';
 const l={id:'real-feed',rocket:'Real vehicle',mission:'Real mission',net:s.O.nowMs()-1000,precise:true,status:'Go',info:'https://example.test/mission'};s.O.space.launches=[l];
 const b=s.w.document.createElement('button');b.dataset.act='watch';b.dataset.arg=l.info;s.w.document.getElementById('stage').append(b);b.click();
 assert.equal(s.w.document.querySelector('.fd-tag').textContent,'awaiting launch update');assert.match(s.w.document.querySelector('.fd-right').textContent,/No forecast available for this launch time/);s.key('Escape');s.O.space.focus=l;s.A.openBriefing();assert.equal(s.w.document.querySelector('.b2-space .b2-row em').textContent,'latest');assert.equal(s.calls.length,0);
});
test('Focused briefing cards scroll before handing remote focus to another card',s=>{
 const card=s.w.document.createElement('section');card.dataset.focus='';card.dataset.scrollFocus='';card.dataset.fid='read';s.w.document.getElementById('v-home').append(card);
 let offset=0;Object.defineProperty(card,'clientHeight',{value:100});Object.defineProperty(card,'scrollTop',{get:()=>offset,set:v=>{offset=Math.min(100,Math.max(0,v));}});
 s.O.focus.focus(card);assert(s.O.focus.move('down'));assert.equal(offset,65);assert(s.O.focus.move('down'));assert.equal(offset,100);s.O.focus.move('down');assert.equal(offset,100);assert(s.O.focus.move('up'));assert.equal(offset,35);assert.equal(s.calls.length,0);
});
test('Ringing briefing keeps D-pad focus in its alarm row and excludes reading cards',s=>{
 launch(s,{launch_at:new Date(s.O.nowMs()+1000).toISOString(),duration_s:1});s.clock.tick(10000);assert(s.A.brief);
 const list=s.O.focus.candidates();assert(list.length);assert(list.every(el=>(el.dataset.act?.startsWith('alarm.')||el.dataset.act==='wake.delay.open')));
 for(let i=0;i<12;i++)s.key('ArrowDown');assert((s.O.focus.current().dataset.act.startsWith('alarm.')||s.O.focus.current().dataset.act==='wake.delay.open'));
 const card=s.w.document.createElement('button');card.dataset.focus='';s.w.document.querySelector('.brief').append(card);s.O.focus.focus(card);assert.equal(s.O.focus.current(),null);s.key('Enter');assert((s.O.focus.current().dataset.act.startsWith('alarm.')||s.O.focus.current().dataset.act==='wake.delay.open'));assert.equal(s.calls.length,0);
});
console.log(count+' polish checks passed; simulated transport, no household commands.');
