/* Verified, first-party optional media. No bundled footage and no demo network. */
(function(){'use strict';
const O=window.OW,W=O.wallpaper,V=W.video={},HOST='https://media.flightday.app';
const codecs={av1:'av01.0.08M.08',hevc:'hvc1.1.6.L120.B0',h264:'avc1.640028'};
V.tier=()=>O.isTV||O.isDream?'sony':O.mode==='panel'?'panel':'desktop';
V.cap=t=>t==='sony'?150e6:t==='panel'?200e6:400e6;
V.url=(value,base=HOST+'/')=>{const u=new URL(value,base);if(u.origin!==HOST||u.username||u.password||u.search||u.hash||!u.pathname.startsWith('/packs/v1/'))throw Error('Untrusted media URL');return u.href;};
const hashOK=x=>typeof x==='string'&&/^[a-f0-9]{64}$/.test(x);
V.manifest=(m,base)=>{if(!['earth','launches'].includes(m?.pack)||!m.version||!m.title||!m.licence_summary||!Array.isArray(m.clips)||!m.clips.length)throw Error('Invalid pack');const seen=new Set();return {...m,clips:m.clips.map(c=>{if(!c.id||seen.has(c.id)||!c.title||!c.credit||!c.licence||!c.source_url||!c.provenance||!(c.duration_s>=24&&c.duration_s<=30)||!c.variants?.length)throw Error('Invalid clip');seen.add(c.id);const record=r=>{if(!hashOK(r?.sha256)||!Number.isSafeInteger(r.bytes)||r.bytes<=0||r.bytes>25*1024*1024)throw Error('Invalid asset');return {...r,url:V.url(r.url,base)};};const poster=Object.fromEntries(Object.entries(c.poster||{}).map(([k,r])=>[k,record(r)]));if(!poster['720'])throw Error('Missing poster');return {...c,poster,variants:c.variants.map(r=>{if(!codecs[r.codec]||![720,1080,2160].includes(r.height)||!(r.fps>0&&r.fps<=30)||!(r.kbps>0)||r.width!==r.height*16/9)throw Error('Invalid variant');return record(r);})};})};};
V.eligible=(r,t)=>r.fps<=30&&r.height<=(t==='panel'?720:1080)&&r.kbps<=(t==='panel'?2000:t==='sony'?4000:6000)&&(t!=='panel'||r.codec!=='av1')&&(t!=='sony'||r.codec!=='h264');
V.choose=async(c,t,mc=navigator.mediaCapabilities)=>{for(const codec of ['av1','hevc','h264'])for(const r of c.variants.filter(r=>r.codec===codec&&V.eligible(r,t)).sort((a,b)=>b.height-a.height)){try{const d=await mc?.decodingInfo({type:'file',powerEfficient:true,video:{contentType:'video/mp4; codecs="'+codecs[codec]+'"',width:r.width,height:r.height,bitrate:r.kbps*1000,framerate:r.fps}});if(d?.supported&&d.smooth&&d.powerEfficient)return r;}catch(_){}}return null;};
V.digest=async bytes=>Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),v=>v.toString(16).padStart(2,'0')).join('');
V.request=async(url,options={})=>{if(O.demo?.active)throw Error('Downloads unavailable in demo');const r=await fetch(url,{credentials:'omit',referrerPolicy:'no-referrer',redirect:'error',signal:AbortSignal.timeout(60000),...options});if(!r.ok)throw Error('Media unavailable');return r;};
let dbPromise;function db(){return dbPromise||=new Promise((resolve,reject)=>{const q=indexedDB.open('flightday-video-v1',1);q.onupgradeneeded=()=>{q.result.createObjectStore('packs',{keyPath:'pack'});q.result.createObjectStore('partial');q.result.createObjectStore('meta');};q.onsuccess=()=>resolve(q.result);q.onerror=()=>reject(q.error);});}
V.store={async run(store,mode,fn){const d=await db();return new Promise((resolve,reject)=>{const tx=d.transaction(store,mode),r=fn(tx.objectStore(store));tx.oncomplete=()=>resolve(r?.result);tx.onerror=()=>reject(tx.error);tx.onabort=()=>reject(tx.error);});},get:(s,k)=>V.store.run(s,'readonly',o=>o.get(k)),all:s=>V.store.run(s,'readonly',o=>o.getAll()),put:(s,v,k)=>V.store.run(s,'readwrite',o=>k===undefined?o.put(v):o.put(v,k)),remove:(s,k)=>V.store.run(s,'readwrite',o=>o.delete(k))};
V.asset=async r=>{let previous=await V.store.get('partial',r.sha256),n=previous?.byteLength||0;if(n>=r.bytes){previous=null;n=0;}const response=await V.request(r.url,n?{headers:{Range:'bytes='+n+'-'}}:{});if(n&&(response.status!==206||!response.headers.get('content-range')?.startsWith('bytes '+n+'-')))previous=null;const reader=response.body.getReader();let chunks=previous?[new Uint8Array(previous)]:[],size=previous?.byteLength||0;try{while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>r.bytes)throw Error('Media size exceeded');chunks.push(value);}}catch(e){if(size<=r.bytes){const part=new Uint8Array(size);let i=0;for(const c of chunks){part.set(c,i);i+=c.length;}await V.store.put('partial',part.buffer,r.sha256);}throw e;}const bytes=new Uint8Array(size);let i=0;for(const c of chunks){bytes.set(c,i);i+=c.length;}if(size!==r.bytes||await V.digest(bytes)!==r.sha256){await V.store.remove('partial',r.sha256);throw Error('Media verification failed');}await V.store.remove('partial',r.sha256);return new Blob([bytes],{type:r.url.endsWith('.webp')?'image/webp':'video/mp4'});};
V.packs=[];V.available=[];V.message='';let downloading=false;
const samePack=(a,b)=>a.pack===b.pack&&a.version===b.version;
const listed=(index,pack)=>index?.packs.some(p=>samePack(p,pack));
let pendingIndex,currentIndex;
function readIndex(){
  if(pendingIndex)return pendingIndex;
  pendingIndex=(async()=>{
    const cached=await V.store.get('meta','index');
    // Refresh the index once on upgrade before authorizing existing downloads.
    if(cached?.checked&&cached.index?.packs?.length&&Date.now()-cached.at<86400000)return cached.index;
    const r=await V.request(HOST+'/packs/v1/index.json',{cache:'no-store'}),index=await r.json();
    if(index?.schema!==1||!Array.isArray(index.packs))throw Error('Invalid index');
    for(const p of index.packs){if(!['earth','launches'].includes(p.pack)||!hashOK(p.sha256)||V.url(p.manifest)!==HOST+'/packs/v1/'+p.pack+'/'+p.version+'/manifest.json')throw Error('Invalid discovery');}
    if(index.packs.length)await V.store.put('meta',{index,at:Date.now(),checked:true},'index');
    else if(cached)await V.store.remove('meta','index');
    return index;
  })().finally(()=>{pendingIndex=null;});
  return pendingIndex;
}
V.load=async(index)=>{
  if(index===undefined)index=O.demo?.active?null:await readIndex().catch(()=>null);
  currentIndex=index;
  if(index)V.emptyIndex=index.packs.length===0;
  V.packs=V.packs.filter(p=>listed(index,p));
  V.available=V.available.filter(p=>listed(index,p));
  if(index){
    // A pack record owns its downloaded clip and poster blobs.
    const stored=await V.store.run('packs','readwrite',store=>{
      const request=store.getAll();
      request.onsuccess=()=>{for(const p of request.result)if(!listed(index,p))store.delete(p.pack);};
      return request;
    });
    const packs=[];
    for(const p of stored.filter(p=>listed(index,p))){try{for(const c of p.clips){if(c.videoBlob.size!==c.variant.bytes||c.posterBlob.size!==c.posterRecord.bytes||await V.digest(await c.videoBlob.arrayBuffer())!==c.variant.sha256||await V.digest(await c.posterBlob.arrayBuffer())!==c.posterRecord.sha256)throw Error('Corrupt cache');}packs.push(p);}catch(_){if(currentIndex===index)await V.store.remove('packs',p.pack);}}
    if(currentIndex===index)V.packs=packs;
  }
  W.refresh?.();
};
V.discover=async()=>{
  if(O.demo?.active)return [];
  const index=await readIndex().catch(async error=>{await V.load(null);throw error;});
  await V.load(index);
  const packs=[];
  for(const p of index.packs){const r=await V.request(V.url(p.manifest)),bytes=await r.arrayBuffer();if(await V.digest(bytes)!==p.sha256)throw Error('Manifest verification failed');const m=V.manifest(JSON.parse(new TextDecoder().decode(bytes)),p.manifest);if(!samePack(m,p))throw Error('Manifest identity failed');packs.push(m);}
  if(currentIndex===index)V.available=packs;
  return V.available;
};
V.download=async pack=>{if(downloading||O.demo?.active)throw Error('Download unavailable');downloading=true;try{const m=V.available.find(m=>m.pack===pack);if(!m)throw Error('Pack unavailable');const clips=[];for(const c of m.clips){const variant=await V.choose(c,V.tier());if(!variant)throw Error('No efficient decoder');const poster=c.poster[String(variant.height)]||c.poster['720'];clips.push({...c,variant,posterRecord:poster,videoBlob:await V.asset(variant),posterBlob:await V.asset(poster)});}const bytes=clips.reduce((n,c)=>n+c.variant.bytes+c.posterRecord.bytes,0),cap=V.cap(V.tier());if(bytes>cap)throw Error('Pack exceeds storage cap');const existing=await V.store.all('packs');let total=existing.filter(p=>p.pack!==pack).reduce((n,p)=>n+p.bytes,0)+bytes;for(const p of existing.filter(p=>p.pack!==pack).sort((a,b)=>a.used-b.used)){if(total<=cap)break;await V.store.remove('packs',p.pack);total-=p.bytes;}if(!V.available.some(p=>samePack(p,m)))throw Error('Pack unavailable');await V.store.put('packs',{...m,clips,bytes,used:Date.now()});await V.load();}finally{downloading=false;}};
V.remove=async pack=>{await V.store.remove('packs',pack);await V.load();};
V.credit=c=>c.credit.startsWith('Real footage · ')?c.credit:'Real footage · '+c.title+' · '+c.credit;
V.html=()=>{const esc=v=>String(v).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));return '<details><summary data-focus>Video loops</summary><p>'+esc(V.message||'Download footage for offline playback. Scenes remain available.')+'</p>'+[...new Set([...V.available,...V.packs].map(p=>p.pack))].map(id=>{const p=V.packs.find(p=>p.pack===id),m=V.available.find(p=>p.pack===id)||p;return '<div class="set"><span>'+esc(m.title)+' · '+(p?(p.bytes/1e6).toFixed(1)+' MB downloaded':(m.clips.reduce((n,c)=>n+Math.min(...c.variants.filter(r=>V.eligible(r,V.tier())).map(r=>r.bytes)),0)/1e6).toFixed(1)+' MB estimated')+'</span><button data-focus data-act="video.'+(p?'remove':'download')+'" data-arg="'+id+'" '+(downloading||!p&&O.demo?.active?'disabled':'')+'>'+(p?'Remove':'Download')+'</button></div>';}).join('')+'<button data-focus data-act="video.list" '+(O.demo?.active?'disabled':'')+'>Check available packs</button></details>';};
V.action=async(act,pack)=>{try{V.message='';if(act==='list')await V.discover();else if(act==='download')await V.download(pack);else await V.remove(pack);}catch(_){V.message='Video unavailable. Scenes are ready; try again later.';}};
V.ready=V.load().catch(()=>{});
// Idle, Wi-Fi-only update check. No demo discovery or implicit initial downloads.
if(!O.demo?.active)setTimeout(async()=>{try{const wifi=navigator.connection?.type==='wifi';if(!wifi||!O.app?.ambient||document.hidden)return;await V.ready;const installed=V.packs;await V.discover();for(const p of installed){const next=V.available.find(m=>m.pack===p.pack);if(next&&next.version!==p.version)await V.download(p.pack);}}catch(_){/* The next check can retry. */}},60000);
})();
