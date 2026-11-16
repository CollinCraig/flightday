/* Omarchy Docker + omarchy-heavy only. One pinned run: raw FE-D3 base and explicit UI layout probes.
 * No scenario, simulation or @ token resolver is implemented by this test. */
const http=require('node:http'),fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict'),crypto=require('node:crypto');
require('./copy-demo-fixture.cjs');const {chromium}=require('playwright'),root=path.resolve(__dirname,'../web'),out=path.resolve(__dirname,'../screenshots/demo/d3-base');
const sha=p=>crypto.createHash('sha256').update(fs.readFileSync(p)).digest('hex'),walk=p=>fs.readdirSync(p,{withFileTypes:true}).flatMap(e=>e.isDirectory()?walk(path.join(p,e.name)):[path.join(p,e.name)]);
const sourceHashes=Object.fromEntries(walk(root).filter(p=>/\.(js|css|html|json)$/.test(p)).map(p=>['web/'+path.relative(root,p),sha(p)]));
const mime={'.js':'text/javascript','.css':'text/css','.html':'text/html','.json':'application/json','.woff2':'font/woff2','.webp':'image/webp','.png':'image/png','.svg':'image/svg+xml'};
const server=http.createServer((req,res)=>{try{const p=path.resolve(root,'.'+new URL(req.url,'http://localhost').pathname.replace(/^\/$/,'/index.html'));if(!p.startsWith(root+path.sep))throw Error();const data=fs.readFileSync(p);res.writeHead(200,{'Content-Type':mime[path.extname(p)]||'application/octet-stream'});res.end(data);}catch{res.writeHead(404);res.end();}});
(async()=>{
 await new Promise(r=>server.listen(0,'127.0.0.1',r));fs.mkdirSync(out,{recursive:true});const base='http://127.0.0.1:'+server.address().port,browser=await chromium.launch({args:['--no-sandbox','--mute-audio']}),reports=[],audits=[];
 function save(){fs.writeFileSync(path.join(out,'goldens.json'),JSON.stringify({phase:'FE-D3 base only; no scenario/simulation/token resolution',sourceHashes,reports,audits},null,2)+'\n');}
 try{for(const mode of ['panel','tv']){
  const page=await browser.newPage({viewport:{width:1920,height:1080},timezoneId:'America/New_York'}),errors=[];page.on('pageerror',e=>errors.push(e.message));page.on('console',m=>{if(m.type()==='error'&&/^tile /.test(m.text()))errors.push(m.text());});
  await page.route('**/*',r=>r.request().url().startsWith(base+'/')?r.continue():r.abort());
  await page.clock.setFixedTime(new Date('2026-11-16T12:00:00Z'));await page.goto(base+'/?demo=1&mode='+mode+'&now=2026-11-16T12:00:00Z');
  await page.waitForFunction(()=>OW.data?.status.connected&&OW.app?.setWorkspace);await page.waitForTimeout(500);
  async function audit(area,format){
   assert.deepEqual(errors,[],mode+' '+area);
   const result=await page.evaluate(()=>{
    const visible=e=>!!e&&e.getClientRects().length&&!e.closest('[hidden]')&&getComputedStyle(e).visibility!=='hidden';
    const readings=[...document.querySelectorAll('.time-reading')].filter(visible).map(e=>({text:e.textContent,size:parseFloat(getComputedStyle(e).fontSize),parent:parseFloat(getComputedStyle(e.parentElement).fontSize),parentClass:e.parentElement.className}));
    const sleep=[...document.querySelectorAll('.sw-time > b')].filter(visible).map(e=>({text:e.textContent,size:parseFloat(getComputedStyle(e).fontSize),reading:parseFloat(getComputedStyle(e.querySelector('.time-reading')||e).fontSize),period:e.querySelector('.time-period')?parseFloat(getComputedStyle(e.querySelector('.time-period')).fontSize):null}));
    return {readings,sleep,stageWidth:document.getElementById('stage').getBoundingClientRect().width};
   });
   for(const t of result.readings)assert(Math.abs(t.size-t.parent)<.2,JSON.stringify({area,format,...t}));
   for(const t of result.sleep){assert(Math.abs(t.size-t.reading)<.2,JSON.stringify(t));if(format==='12h'){assert(t.size>result.stageWidth*.02,JSON.stringify(t));assert(t.period===null||t.period>=13,JSON.stringify(t));}}
   audits.push({mode,area,format,...result});save();
  }
  async function shot(kind,area){await audit(area,'12h');const file=mode+'-'+kind+'-'+area+'.png';await page.screenshot({path:path.join(out,file),animations:'disabled'});reports.push({file,mode,kind,area,viewport:'1920x1080',sha256:sha(path.join(out,file))});save();console.log('CAPTURE',file);}
  for(const area of ['home','space','house','night','status']){await page.evaluate(a=>OW.app.setWorkspace(a),area);await page.waitForTimeout(150);for(const format of ['24h','both','12h']){await page.evaluate(f=>OW.config.set('display.timeFormat',f),format);await page.waitForTimeout(80);await audit(area,format);}await shot('canonical-base',area);}
  await page.evaluate(()=>OW.app.openBriefing());assert(await page.locator('.brief').isVisible());await shot('canonical-base','briefing');await page.locator('[data-act="brief.dismiss"]').click();await page.waitForTimeout(800);await page.evaluate(()=>OW.app.enterAmbient('base-fixture'));await shot('canonical-base','ambient');await page.keyboard.press('Escape');
  // Explicit receiver fixture for layout, deliberately independent of unresolved @ values.
  await page.evaluate(()=>{
   const n=OW.nowMs();OW.data.state.due=[{id:'qa-books',title:'Library books due',at:n+3600000},{id:'qa-water',title:'Pay water bill',at:n+7200000}];
   const day={key:'monday',name:'Monday',short:'mon',time:'07:00',bedtime:'22:45',crew:'both',on:true,upBy:'00:00'};
   OW.data.state.launch={days:[day],target:{...day,at:n+86400000,label:'Tomorrow'},master:true,enabled:true,time:'07:00',sleeping:false,scripts:false,mornings:[]};
   OW.data.emit('all');OW.app.setWorkspace('home');
  });await page.waitForTimeout(200);
  const rows=await page.evaluate(()=>{
   const tile=document.querySelector('.tile-due'),list=tile.querySelector('.rows'),bounds=list.getBoundingClientRect();
   return [...list.querySelectorAll('.row.due')].map(e=>{const r=e.getBoundingClientRect(),a=e.querySelector('.due-when').getBoundingClientRect(),b=e.querySelector('.due-in').getBoundingClientRect(),t=e.querySelector('.time-reading');return {text:e.textContent,top:r.top,bottom:r.bottom,listTop:bounds.top,listBottom:bounds.bottom,when:a.top,in:b.top,nowrap:getComputedStyle(t).whiteSpace};});
  });assert.equal(rows.length,2);for(const r of rows){assert(r.top>=r.listTop-.5&&r.bottom<=r.listBottom+.5,JSON.stringify(r));assert(Math.abs(r.when-r.in)<2,JSON.stringify(r));assert.equal(r.nowrap,'nowrap');}audits.push({mode,area:'home',twoRows:rows});await shot('layout-probe','home');
  await page.evaluate(()=>{const n=OW.nowMs();OW.data.state.due=Array.from({length:8},(_,i)=>({id:'qa-'+i,title:'Layout item '+(i+1),at:n+(i+1)*3600000}));OW.data.emit('all');});await page.waitForTimeout(150);
  const scroll=await page.evaluate(()=>{const list=document.querySelector('.tile-due .rows');list.scrollTop=list.scrollHeight;const end=list.lastElementChild.getBoundingClientRect(),r=list.getBoundingClientRect();return {overflow:getComputedStyle(list).overflowY,height:list.clientHeight,content:list.scrollHeight,scrollTop:list.scrollTop,lastBottom:end.bottom,bottom:r.bottom,rows:[...list.children].map(e=>({height:e.getBoundingClientRect().height,shrink:getComputedStyle(e).flexShrink}))};});
  assert.equal(scroll.overflow,'auto');assert(scroll.content>scroll.height&&scroll.scrollTop>0,JSON.stringify(scroll));assert(scroll.lastBottom<=scroll.bottom+1,JSON.stringify(scroll));assert(scroll.rows.every(r=>r.shrink==='0'&&r.height>35));audits.push({mode,area:'home',overflowProbe:scroll});await shot('layout-probe','home-scroll');
  assert.equal(await page.evaluate(()=>OW.demo.phase),'base-fixture');assert.equal(await page.evaluate(()=>OW.demo.rulesReady),false);await page.close();
 }console.log('PASS',reports.length,'combined base/layout captures;',audits.length,'typography and overflow audits');}
 finally{await browser.close();server.close();}
})().catch(e=>{console.error(e);server.close();process.exitCode=1;});
