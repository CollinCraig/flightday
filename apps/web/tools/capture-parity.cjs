/* Reusable offline demo captures. Run only on Omarchy through omarchy-heavy.
 * Legacy live-provider probes are replaced by the canonical demo contract:
 * sample weather, simulated equipment, isolated transport and honest standby. */
const fs=require('node:fs'),path=require('node:path'),http=require('node:http'),assert=require('node:assert/strict'),crypto=require('node:crypto');
const profiles={
 briefing:[['clear','briefing'],['clear','night']],
 'client-followup':[['clear','home'],['clear','night'],['clear','settings'],['clear','briefing'],['clear','ambient']],
 climate:[['clear','home'],['clear','house'],['clear','night']],
 parity:['home','house','night','status','space','settings','briefing','ambient'].map(a=>['clear',a]),
 polish:['home','house','night','status','space','settings','briefing','ambient'].map(a=>['clear',a]),
 'rain-nowcast':[['rain-soon','home'],['rain-soon','briefing'],['rain-soon','ambient'],['storm-alert','sleeping']],
 rename:[['clear','home'],['clear','settings']],
 'sleep-schedule':[['clear','night'],['clear','settings']],
 'smart-comfort':[['clear','house'],['clear','night'],['clear','settings']],
 'time-format':[['clear','home','12h'],['clear','home','24h'],['clear','settings','24h']],
 'weather-link':[['clear','home'],['clear','briefing']],
 'weather-order':[['clear','home'],['rain-soon','briefing'],['storm-alert','sleeping']],
 'weather-source':[['clear','home'],['clear','briefing'],['rain-soon','home']],
 roles:[['clear','home'],['clear','house'],['clear','night'],['clear','status']],
};
exports.run=async function(profile){
 assert(profiles[profile],'Unknown capture profile');require('./copy-demo-fixture.cjs');
 const {chromium}=require('playwright'),root=path.resolve(__dirname,'../web'),out=path.resolve(__dirname,'../screenshots/demo-legacy',profile);
 fs.mkdirSync(out,{recursive:true});
 const server=http.createServer((req,res)=>{try{const u=new URL(req.url,'http://localhost'),file=path.resolve(root,'.'+decodeURIComponent(u.pathname==='/'?'/index.html':u.pathname));if(!file.startsWith(root+path.sep)||req.method!=='GET'||/\.local(?:\.|\/)|house\.local/.test(file))throw Error();const body=fs.readFileSync(file);res.writeHead(200,{'Content-Type':({'.html':'text/html','.js':'text/javascript','.css':'text/css','.json':'application/json','.woff2':'font/woff2','.png':'image/png','.webp':'image/webp','.svg':'image/svg+xml','.jpg':'image/jpeg'})[path.extname(file)]||'application/octet-stream'});res.end(body);}catch{res.writeHead(404);res.end();}});
 await new Promise(r=>server.listen(0,'127.0.0.1',r));const base='http://127.0.0.1:'+server.address().port;
 let browser;const reports=[];let checks=0;const check=(condition,message)=>{assert(condition,message);checks++;};
 try{browser=await chromium.launch({headless:true,args:['--no-sandbox','--mute-audio'],executablePath:process.env.OW_CHROMIUM});
 for(const mode of ['panel','tv'])for(const [scenario,area,format]of profiles[profile]){
  const viewport=mode==='panel'?{width:1920,height:1080}:{width:1280,height:720},page=await browser.newPage({viewport,timezoneId:'America/New_York'}),errors=[],blocked=[];
  page.setDefaultTimeout(15000);page.on('pageerror',e=>errors.push(e.message));page.on('console',m=>{if(m.type()==='error'&&/^tile /.test(m.text()))errors.push(m.text());});
  await page.route('**/*',route=>{const u=route.request().url();if(u.startsWith(base+'/'))return route.continue();blocked.push(u);return route.abort();});
  await page.addInitScript(()=>{let seed=17;Math.random=()=>((seed=seed*16807%2147483647)-1)/2147483646;});
  await page.clock.setFixedTime(new Date('2026-11-16T12:00:00Z'));
  await page.goto(base+'/?demo=1&mode='+mode+'&scenario='+scenario+'&space=snapshot&now=2026-11-16T12:00:00Z&kb=1');
  try { await page.waitForFunction(()=>OW.demo?.rulesReady&&OW.data?.status.connected&&OW.app?.setWorkspace&&OW.data.state.launch?.days?.length===7); } catch(e) { throw Error('Demo boot timeout: '+JSON.stringify({errors,state:await page.evaluate(()=>({phase:window.OW?.demo?.phase,connected:window.OW?.data?.status?.connected,days:window.OW?.data?.state?.launch?.days?.length,app:!!window.OW?.app}))})); }
  if(errors.length)throw Error('Demo boot: '+JSON.stringify(errors));
  await page.evaluate(()=>{if(OW.app.brief)document.querySelector('[data-act="brief.dismiss"]')?.click();});await page.waitForTimeout(750);
  if(format)await page.evaluate(f=>{OW.config.set('display.timeFormat',f);OW.app.tick(true);},format);
  if(area==='settings'){await page.locator('[data-act="settings"]').first().click();await page.waitForFunction(()=>OW.app.settings);}
  else if(area==='briefing'){await page.evaluate(()=>OW.app.openBriefing());await page.waitForFunction(()=>OW.app.brief);}
  else if(area==='sleeping'){await page.waitForFunction(()=>!!OW.app.night);await page.keyboard.press('Enter');await page.waitForFunction(()=>!!OW.app.night.overlay);}
  else if(area==='ambient'){await page.evaluate(()=>OW.app.enterAmbient('manual'));await page.waitForFunction(()=>OW.app.ambient);}
  else await page.evaluate(a=>OW.app.setWorkspace(a),area);
  await page.waitForTimeout(750);
  const audit=await page.evaluate(({profile,area})=>{
   const visible=e=>e&&e.getClientRects().length&&!e.closest('[hidden]')&&getComputedStyle(e).visibility!=='hidden';
   const stage=document.getElementById('stage').getBoundingClientRect(),rail=document.getElementById('demo-rail').getBoundingClientRect(),chip=document.getElementById('demo-house-chip');
   const root=area==='settings'?document.getElementById('settings'):area==='briefing'?document.getElementById('liftoff'):area==='ambient'?document.getElementById('ambient'):area==='sleeping'?document.getElementById('softoff'):document.querySelector('.view.on');
   const controls=[...root.querySelectorAll('[data-focus]')].filter(e=>visible(e)&&!e.disabled);
   const weather=OW.data.state.weather,climate=OW.data.state.climate;
   return {demo:OW.demo.active,connected:OW.data.status.connected,sampleChip:visible(chip)&&/demo|sample/i.test(chip.textContent),stageFits:stage.left>=-1&&stage.right<=innerWidth+1&&stage.top>=-1&&stage.bottom<=rail.top+1,rootVisible:visible(root),contentLength:root.textContent.trim().length,controls:controls.length,ownedSky:getComputedStyle(document.getElementById('bgA')).backgroundImage.includes('radial-gradient'),wallpaper:!!OW.bg.current||!!OW.bg.currentUrl,credit:document.getElementById('feedCredit').textContent.trim(),outboundWeather:!!document.querySelector('[data-act="weather.accuweather"]'),weatherSource:weather?.source,sampleWeather:OW.weatherSource.credit(weather)==='Sample data',climateMode:climate?.mode,climateId:climate?.id,scheduleDays:OW.data.state.sleepSchedule?.days?.length,format:OW.time.mode(),roleMappingMatches:climate?.id===OW.roles.get('thermostat')&&OW.data.state.roborock?.id===OW.roles.get('vacuum'),smartComfortAvailable:!!OW.data.state.smartComfort?.available,ws:OW.app.ws};
  },{profile,area});
  check(errors.length===0,JSON.stringify(errors));check(audit.demo&&audit.connected,'Demo transport unavailable');check(audit.sampleChip,'Sample label missing');check(audit.stageFits,'Stage escapes demo rail');check(audit.rootVisible&&audit.contentLength>0,profile+' '+mode+' '+scenario+' '+area+': surface is empty');check(audit.ownedSky&&!audit.wallpaper&&!audit.credit,'Private wallpaper or false credit');check(!audit.outboundWeather,'Demo must not advertise a live weather action');
  if(profile.startsWith('weather')||profile==='rain-nowcast'||profile==='client-followup')check(audit.sampleWeather||/sample/i.test(audit.weatherSource||''),'Weather must identify sample data');
  if(profile==='roles')check(audit.roleMappingMatches,'Demo roles and read models disagree');
  if(profile==='climate')check(!!audit.climateId&&!!audit.climateMode,'Configured simulated thermostat missing');
  if(profile==='sleep-schedule')check(audit.scheduleDays===7,'Shared seven-day schedule missing');
  if(format)check(audit.format===format,'Time override not applied');
  if(!['briefing','ambient','settings','sleeping'].includes(area))check(audit.ws===area,'Workspace navigation failed');
  const file=mode+'-'+scenario+'-'+area+(format?'-'+format:'')+'.png';await page.screenshot({path:path.join(out,file),animations:'disabled'});
  reports.push({file,sha256:crypto.createHash('sha256').update(fs.readFileSync(path.join(out,file))).digest('hex'),mode,scenario,area,audit,blockedRequests:blocked.length});await page.close();
 }
 fs.writeFileSync(path.join(out,'captures.json'),JSON.stringify({profile,at:new Date().toISOString(),source:'Canonical synthetic demo, fixed clock, seeded randomness, local fixture server; external requests blocked. No live-provider acceptance.',checks,reports},null,2)+'\n');
 console.log('PASS '+profile+': '+reports.length+' captures, '+checks+' assertions');return {profile,captures:reports.length,checks};
 }finally{await browser?.close();await new Promise(r=>server.close(r));}
};

if(require.main===module)exports.run('parity').catch(e=>{console.error(e);process.exitCode=1;});
