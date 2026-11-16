/* Omarchy Docker + omarchy-heavy only. Targeted FE-W5 correction goldens from a pinned source copy. */
const http=require('node:http'),fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict'),crypto=require('node:crypto');
require('./copy-demo-fixture.cjs');
const {chromium}=require('playwright'),root=path.resolve(__dirname,'../web'),out=path.resolve(__dirname,'../screenshots/demo/polish');
const sha=p=>crypto.createHash('sha256').update(fs.readFileSync(p)).digest('hex');
const walk=p=>fs.readdirSync(p,{withFileTypes:true}).flatMap(e=>e.isDirectory()?walk(path.join(p,e.name)):[path.join(p,e.name)]);
const sourceHashes=Object.fromEntries(walk(root).filter(p=>/\.(js|css|html|json)$/.test(p)).map(p=>['web/'+path.relative(root,p),sha(p)]));
const mime={'.js':'text/javascript','.css':'text/css','.html':'text/html','.json':'application/json','.woff2':'font/woff2','.webp':'image/webp','.png':'image/png','.svg':'image/svg+xml'};
const server=http.createServer((req,res)=>{try{const p=path.resolve(root,'.'+new URL(req.url,'http://localhost').pathname.replace(/^\/$/,'/index.html'));if(!p.startsWith(root+path.sep))throw Error();const data=fs.readFileSync(p);res.writeHead(200,{'Content-Type':mime[path.extname(p)]||'application/octet-stream'});res.end(data);}catch{res.writeHead(404);res.end();}});
(async()=>{
 await new Promise(r=>server.listen(0,'127.0.0.1',r));fs.mkdirSync(out,{recursive:true});
 const base='http://127.0.0.1:'+server.address().port,browser=await chromium.launch({args:['--no-sandbox','--mute-audio']}),reports=process.argv.includes('--house-only')?JSON.parse(fs.readFileSync(path.join(out,'goldens.json'))).reports:[];
 try{
  async function open(mode,scenario){
   const page=await browser.newPage({viewport:{width:1920,height:1080},timezoneId:'America/New_York'}),errors=[],requests=[];
   page.on('pageerror',e=>errors.push(e.message));page.on('console',m=>{if(m.type()==='error'&&/^tile /.test(m.text()))errors.push(m.text());});
   await page.route('**/*',r=>{const u=r.request().url();requests.push(u);return u.startsWith(base+'/')?r.continue():r.abort();});
   await page.addInitScript(()=>{let seed=17;Math.random=()=>((seed=(seed*16807)%2147483647)-1)/2147483646;});
   await page.clock.setFixedTime(new Date('2026-11-14T12:00:00Z'));
   await page.goto(base+'/?mode='+mode+'&now=2026-11-14T12:00:00Z'+(scenario?'&demo=1&scenario='+scenario:''));
   await page.waitForFunction(()=>OW.app?.setWorkspace);if(scenario)await page.waitForFunction(()=>OW.data?.status.connected&&OW.data.state.launch?.days?.length===7);
   await page.waitForTimeout(1800);return {page,errors,requests};
  }
  async function shot(ctx,mode,scenario,area){
   const {page,errors,requests}=ctx;assert.deepEqual(errors,[],mode+' '+scenario+' '+area);
   const layout=await page.evaluate(({demo,area})=>{
    const rect=e=>{const r=e.getBoundingClientRect();return {left:r.left,right:r.right,top:r.top,bottom:r.bottom};};
    const visible=e=>!!e&&e.getClientRects().length&&!e.closest('[hidden]');
    const problems=[];let rail=null,stage=rect(document.getElementById('stage'));
    if(demo){
     const r=document.getElementById('demo-rail'),chip=document.getElementById('demo-house-chip');rail=rect(r);const c=rect(chip);
     if(stage.bottom>rail.top+.5)problems.push('stage overlaps demo rail');
     if(c.top<rail.top||c.bottom>rail.bottom||c.left<rail.left||c.right>rail.right)problems.push('chip escapes own rail');
     if(!visible(chip))problems.push('chip missing');
     if(document.querySelector('[data-act="weather.accuweather"]'))problems.push('demo outbound weather button');
     if(document.getElementById('feedCredit').textContent.trim()||document.querySelector('.ac-credit'))problems.push('demo background credit');
     if(!getComputedStyle(document.getElementById('bgA')).backgroundImage.includes('radial-gradient'))problems.push('missing owned sky');
     if(OW.bg.currentUrl||OW.bg.current)problems.push('wallpaper selected in demo');
    }
    if(area==='home'){
     const reading=document.querySelector('.view.on .event-when .time-reading');
     if(reading&&getComputedStyle(reading).whiteSpace!=='nowrap')problems.push('time can break');
     const when=document.querySelector('.view.on .event-when'),inside=document.querySelector('.view.on .event-in');
     if(when&&inside&&Math.abs(when.getBoundingClientRect().top-inside.getBoundingClientRect().top)>2)problems.push('Next wraps despite available width');
     const leave=document.querySelector('.view.on .hero .leave');if(when&&leave&&leave.textContent.includes(when.textContent))problems.push('duplicate event time');
    }
    for(const button of document.querySelectorAll('.th .weather-accu'))if(visible(button)){
     const b=rect(button);if(button.scrollWidth>button.clientWidth+1)problems.push('button text clips');
     let parent=button.parentElement;while(parent&&parent!==document.getElementById('stage')){const p=rect(parent),s=getComputedStyle(parent);if(/hidden|clip/.test(s.overflowX)&&(b.left<p.left-1||b.right>p.right+1))problems.push('button clipped by '+parent.className);parent=parent.parentElement;}
    }
    return {problems,stage,rail,gradient:getComputedStyle(document.getElementById('bgA')).backgroundImage};
   },{demo:scenario!=='house',area});
   assert.deepEqual(layout.problems,[],mode+' '+scenario+' '+area);
   if(scenario!=='house')assert(!requests.some(u=>/\/(?:img|backgrounds)\/.*(?:omarchy|liftoff)/i.test(u)),'unlicensed background requested');
   const file=mode+'-'+scenario+'-'+area+'.png';await page.screenshot({path:path.join(out,file),animations:'disabled'});
   const previous=reports.findIndex(r=>r.file===file);if(previous>=0)reports.splice(previous,1);reports.push({file,mode,scenario,area,viewport:'1920x1080',sha256:sha(path.join(out,file)),...layout});
   fs.writeFileSync(path.join(out,'goldens.json'),JSON.stringify({sourceHashes,reports},null,2)+'\n');console.log('CAPTURE',file);
  }
  for(const mode of ['panel','tv']){
   for(const scenario of (process.argv.includes('--house-only')?[]:['clear','storm-alert','night','alarm'])){
    const ctx=await open(mode,scenario),page=ctx.page;
    const areas=scenario==='clear'?['home','space','house','night','status']:scenario==='night'?['night']:['home'];
    for(const area of areas){await page.evaluate(a=>OW.app.setWorkspace(a),area);await page.waitForTimeout(160);await shot(ctx,mode,scenario,area);}
    if(scenario==='clear'||scenario==='storm-alert'){
     await page.evaluate(()=>OW.app.openBriefing());assert(await page.locator('.brief').isVisible());await shot(ctx,mode,scenario,'briefing');
     if(scenario==='clear'){await page.locator('[data-act="brief.dismiss"]').click();await page.waitForTimeout(800);await page.evaluate(()=>OW.app.enterAmbient('polish'));await shot(ctx,mode,scenario,'ambient');}
    }
    await page.evaluate(()=>OW.bg.next({force:true,item:OW.bgBundled[0]}));assert.equal(await page.evaluate(()=>OW.bg.currentUrl),'');await page.close();
   }
   // General renderer/layout regression: real mode, synthetic state, no household access.
   const ctx=await open(mode,null),page=ctx.page;
   for(const mixed of [false,true]){
    await page.evaluate(mixed=>{
     const n=OW.nowMs(),event={id:'qa-sync',title:'Team sync',start:n+3600000,end:n+5400000,state:'next'};
     OW.data.state.events=[event];OW.data.state.calendar={available:true};OW.data.agenda=()=>({today:[event],tomorrow:[],later:[],next:event,current:null});
     OW.data.state.weather={temp:78,unit:'°',text:'Clear',summary:'Clear',condition:'clear',high:82,low:68,feels:78,hours:[{t:n,temp:78,condition:'clear',pop:0}],source:mixed?'AccuWeather':'Open-Meteo',hoursSource:'Open-Meteo',dailySource:'Open-Meteo',feelsSource:'Open-Meteo'};
     OW.data.emit('all');OW.app.setWorkspace('home');
    },mixed);await page.waitForTimeout(200);
    const credit=await page.evaluate(()=>OW.weatherSource.credit(OW.data.state.weather));assert(mixed?credit.startsWith('AccuWeather'):credit==='Open-Meteo');
    // Probe the original narrow-card failure, then restore the actual layout for the golden.
    const narrow=await page.evaluate(()=>{
     const th=document.querySelector('.tile-weather > .th'),button=th?.querySelector('.weather-accu');if(!button)return [];
     const failures=[],prior=th.style.width;
     for(const width of ['34cqw','28cqw','22cqw']){
      th.style.width=width;const b=button.getBoundingClientRect(),h=th.getBoundingClientRect();
      if(b.left<h.left-1||b.right>h.right+1||b.bottom>h.bottom+1||button.scrollWidth>button.clientWidth+1)failures.push(width);
     }th.style.width=prior;return failures;
    });assert.deepEqual(narrow,[],'narrow weather header clips action');
    await shot(ctx,mode,'house',mixed?'home-mixed-weather':'home');
   }await page.close();
  }
  console.log('PASS',reports.length,'targeted correction captures');
 }finally{await browser.close();server.close();}
})().catch(e=>{console.error(e);server.close();process.exitCode=1;});
