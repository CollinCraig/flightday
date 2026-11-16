// Rendered CSS text audit. Default Tokyo surface is #121520; opaque control fills override it.
const {chromium}=require('playwright'),fs=require('node:fs'),assert=require('node:assert/strict');
(async()=>{
 const b=await chromium.launch({headless:true,executablePath:process.env.OW_CHROMIUM}),rows=[];
 try {for(const area of ['home','space','status','night','settings','ambient']){
  const p=await b.newPage({viewport:{width:1920,height:1080},timezoneId:'America/New_York'});
  await p.goto('http://127.0.0.1:8766/?demo=1&mode=tv&ws='+(area==='settings'||area==='ambient'?'home':area),{waitUntil:'domcontentloaded'});await p.waitForTimeout(11000);
  if(await p.locator('[data-act="brief.dismiss"]').isVisible()) {await p.locator('[data-act="brief.dismiss"]').click();await p.waitForTimeout(800);}
  if(area==='settings')await p.locator('#bar [data-act="settings"]').click();
  if(area==='ambient')await p.evaluate(()=>OW.app.setWorkspace('ambient'));
  const audit=await p.evaluate(area=>{
   const lum=c=>{c=c.map(v=>v/255).map(v=>v<=.04045?v/12.92:((v+.055)/1.055)**2.4);return .2126*c[0]+.7152*c[1]+.0722*c[2];}, parse=s=>(s.match(/[\d.]+/g)||[]).map(Number);
   const root=document.querySelector(area==='settings'?'#settings':area==='ambient'?'#ambient':'.view.on');
   const failures=[],small=[],seen=new Map();
   for(const e of root.querySelectorAll('*')){
    if(!e.getClientRects().length||e.closest('[hidden]')||![...e.childNodes].some(n=>n.nodeType===3&&n.textContent.trim()))continue;
    const style=getComputedStyle(e);if(style.visibility==='hidden')continue;
    let bg=[18,21,32],parent=e;
    while(parent&&parent!==root.parentElement){const c=parse(getComputedStyle(parent).backgroundColor);if(c.length>=3&&(c[3]??1)>.95){bg=c.slice(0,3);break;}parent=parent.parentElement;}
    const color=parse(style.color),a=color[3]??1,fg=color.slice(0,3).map((v,i)=>v*a+bg[i]*(1-a));
    const l1=lum(fg),l2=lum(bg),ratio=(Math.max(l1,l2)+.05)/(Math.min(l1,l2)+.05),item={selector:e.className,text:e.textContent.trim().slice(0,50),color:style.color,background:bg,ratio:+ratio.toFixed(2)};
    seen.set(style.color,item);if(ratio<4.5)failures.push(item);
    const matrix=e.tagName.toLowerCase()==='text'&&e.getScreenCTM?.(), scale=matrix?Math.hypot(matrix.a,matrix.b):1, renderedSize=parseFloat(style.fontSize)*scale;
    if(renderedSize<15.99)small.push({...item,size:style.fontSize,renderedSize});
   }
   return {colors:[...seen.values()],failures,small};
  },area);
  rows.push({area,...audit});console.log(area,JSON.stringify({low:audit.failures,small:audit.small}));await p.close();
 }
 fs.writeFileSync('screenshots/parity/contrast.json',JSON.stringify({checkedAt:new Date().toISOString(),method:'Rendered text colours against #121520 or the opaque control fill; no image sampling',rows},null,2)+'\n');
 assert(rows.every(r=>!r.failures.length&&!r.small.length),'Text contrast or TV size violations remain');
 }finally{await b.close();}
})().catch(e=>{console.error(e.message);process.exitCode=1;});
