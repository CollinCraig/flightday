/* Fixture-only UI QA. Run on Omarchy in Docker through omarchy-heavy; never on the MacBook.
 * No credentials, HA, wallhub, household services or device bridge are used. */
const http=require('node:http'),fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict');
const crypto=require('node:crypto');
const {chromium}=require('playwright'),root=path.resolve(__dirname,'../web'),out=path.resolve(__dirname,'../screenshots/house-check');
const sourceHashes=Object.fromEntries(['js/house-check.js','js/app.js','js/views.js','css/app.css','data.js'].map(p=>[p,crypto.createHash('sha256').update(fs.readFileSync(path.join(root,p))).digest('hex')]));
const mime={'.js':'text/javascript','.css':'text/css','.html':'text/html','.woff2':'font/woff2','.webp':'image/webp','.png':'image/png','.svg':'image/svg+xml'};
const server=http.createServer((req,res)=>{try{const file=path.resolve(root,'.'+new URL(req.url,'http://localhost').pathname.replace(/^\/$/,'/index.html'));if(!file.startsWith(root+path.sep))throw Error();const data=fs.readFileSync(file);res.writeHead(200,{'Content-Type':mime[path.extname(file)]||'application/octet-stream'});res.end(data);}catch(_){res.writeHead(404);res.end();}});
(async()=>{await new Promise(r=>server.listen(0,'127.0.0.1',r));fs.mkdirSync(out,{recursive:true});const base='http://127.0.0.1:'+server.address().port,reports=[];
const browser=await chromium.launch({headless:true,args:['--mute-audio','--no-sandbox']});try{
for(const mode of ['panel','tv']){
 const page=await browser.newPage({viewport:{width:1920,height:1080},timezoneId:'America/New_York'}),errors=[];
 page.on('pageerror',e=>errors.push(e.message));page.on('console',m=>{if(m.type()==='error'&&/^tile /.test(m.text()))errors.push(m.text());});
 await page.route('**/*',route=>route.request().url().startsWith(base+'/')?route.continue():route.abort());
 await page.addInitScript(()=>localStorage.setItem('ow.settings.v1',JSON.stringify({provider:'local',demo:false,ha:{url:'',token:''},wallhub:{url:'',token:''},schedule:{launchEnabled:false,offEnabled:false},ambient:{idleMin:120},cams:{autoLive:false},tv:{autoReturn:false},room:'living room'})));
 await page.goto(base+'/?mode='+mode+'&kb=1');await page.waitForFunction(()=>window.OW?.app?.deviceId);await page.waitForTimeout(300);
 await page.evaluate(()=>{window.houseCheckCalls=[];OW.data.call=(action)=>{houseCheckCalls.push(action);throw Error('Fixture capture refuses household actions');};document.querySelector('[data-act="ws"][data-arg="status"]').click();});
 async function load(name,{sleep=false,missing=false}={}){
  const f=JSON.parse(fs.readFileSync(path.join(root,'test/fixtures/house_check',name+'.json'),'utf8'));
  await page.evaluate(({f,sleep,missing})=>{
   OW.config.set('room',sleep?'bedroom':'living room');
   const states={'sensor.house_check':f,'input_boolean.sleep_mode':{state:sleep?'on':'off'}};
   if(!missing)Object.assign(states,{'script.house_check_dismiss':{state:'off'},'input_number.house_check_battery_low':{state:'20',attributes:{min:5,max:50,step:5}},'input_text.house_check_ignore':{state:'',attributes:{max:255}},'input_text.house_check_dismissed':{state:f.attributes.dismissed.join(',')},'sensor.porch_battery':{state:'19',attributes:{friendly_name:'Porch battery'}}});
   OW.data.state.houseCheck=OW.houseCheck.read(states,true,{},[{id:'fixture-device',name:'Fixture porch device'}]);OW.data.emit('all');
  },{f,sleep,missing});await page.waitForTimeout(120);
 }
 async function shot(name){
  await page.waitForTimeout(180);const layout=await page.evaluate(()=>{
   const root=OW.app.settings?document.getElementById('settings'):OW.app.brief?document.getElementById('liftoff'):document.querySelector('.view.on');
   const visible=e=>!e.closest('[hidden]')&&e.getClientRects().length;
   const horizontal=[...root.querySelectorAll('.house-check,.house-check-lines,.house-check-settings,.house-check-item,.settings-detail,.mcol')].filter(visible).filter(e=>e.scrollWidth>e.clientWidth+2).map(e=>({class:e.className,width:e.clientWidth,content:e.scrollWidth,children:[...e.children].map(c=>({class:c.className,width:c.clientWidth,content:c.scrollWidth}))}));
   const outside=[...root.querySelectorAll('.tile-houseCheck,.modal-win')].filter(visible).filter(e=>{const r=e.getBoundingClientRect();return r.left<0||r.right>innerWidth+1||r.top<0||r.bottom>innerHeight+1}).map(e=>e.className);
   return {horizontal,outside,card:!!root.querySelector('.house-check'),briefing:!!root.querySelector('.brief-house-check'),calls:houseCheckCalls.length};
  });if(layout.horizontal.length||layout.outside.length)await page.screenshot({path:path.join(out,'failed-'+name+'-'+mode+'.png')});assert.equal(errors.length,0,errors.join('\n'));assert.equal(layout.calls,0);assert.deepEqual(layout.horizontal,[],name+' horizontal overflow');assert.deepEqual(layout.outside,[],name+' outside viewport');
  const file=name+'-'+mode+'.png';await page.screenshot({path:path.join(out,file)});reports.push({file,mode,fixture:true,viewport:'1920x1080',...layout});console.log('CAPTURE',file);fs.writeFileSync(path.join(out,'captures.json'),JSON.stringify({sourceHashes,reports},null,2)+'\n');return layout;
 }
 for(const name of ['ok-one','ok-three','ok-resolved','all_clear','raw','stale','none','failed','dismissed']){await load(name);await shot('status-'+name);}
 await load('ok-three',{sleep:true});assert.equal((await shot('status-bedroom-sleep')).card,false);
 await load('dismissed');await page.locator('[data-act="settings"]').click();if(mode==='tv')await page.locator('[data-act="settings.group"][data-arg="house-check"]').click();else await page.locator('.house-check-settings').scrollIntoViewIfNeeded();await shot('settings-dismissed');
 // Test standard TV group/detail navigation and return, without leaving a focus trap.
 if(mode==='tv'){await page.keyboard.press('ArrowRight');await page.keyboard.press('Escape');assert(await page.locator('[data-fid="settings-group-house-check"]').evaluate(e=>e===document.activeElement));}
 await load('none',{missing:true});if(mode==='panel')await page.locator('.house-check-settings').scrollIntoViewIfNeeded();await shot('settings-standby');await page.locator('[data-act="settings.close"]').click();
 await load('ok-three');await page.evaluate(()=>OW.app.openBriefing());assert.equal((await shot('briefing-ok')).briefing,true);await page.locator('[data-act="brief.dismiss"]').click();await page.waitForTimeout(750);
 await load('raw');await page.evaluate(()=>OW.app.openBriefing());assert.equal((await shot('briefing-raw')).briefing,true);await page.locator('[data-act="brief.dismiss"]').click();await page.waitForTimeout(750);
 await load('ok-three',{sleep:true});await page.evaluate(()=>OW.app.openBriefing());assert.equal((await shot('briefing-bedroom-sleep')).briefing,false);await page.close();
}
console.log('PASS',reports.length,'fixture captures, no external requests or household actions');
}finally{await browser.close();await new Promise(r=>server.close(r));}})().catch(e=>{console.error(e);server.close();process.exitCode=1;});
