/* Retain an opaque decoded poster beneath the first decoded video frame. */
(function(){'use strict';const O=window.OW,W=O.wallpaper,V=W.video;let root,video,poster,clip,key='',generation=0,loading=false,dead=new Set(),urls=[],frameID=0,watchdog=0,retire=0,videoURL='',probeAt=0,guard=new W.Guard(),blocked=false,clearAt=0;
V.metrics={frames:0,choice:null};
function release(){clearTimeout(watchdog);if(video){if(frameID)video.cancelVideoFrameCallback?.(frameID);frameID=0;video.pause();video.removeAttribute('src');video.load();video.remove();video=null;}if(videoURL){URL.revokeObjectURL(videoURL);urls=urls.filter(u=>u!==videoURL);videoURL='';}V.metrics.choice=null;}
V.stop=()=>{generation++;loading=false;clearTimeout(retire);release();root?.remove();root=null;poster=null;clip=null;key='';urls.forEach(u=>URL.revokeObjectURL(u));urls=[];};
V.canRun=s=>!s.night&&s.policy.run&&!s.policy.hard;
V.sync=(s,allow)=>{const pref=s.prefs.wallpaper,pack=V.packs.find(p=>p.pack===pref.pack)||(!pref.pack?V.packs[0]:null),c=pack?.clips.find(c=>V.eligible(c.variant,V.tier())&&!dead.has(c.variant.sha256));
if(pref.source==='scenes'||!c||s.policy.black){V.stop();return false;}
if(guard.level>=1){V.stop();return false;}const run=allow&&V.canRun(s);if(!V.canRun(s)){blocked=true;clearAt=0;}else if(blocked){clearAt||=performance.now();if(performance.now()-clearAt>=120000){blocked=false;clearAt=0;}}
if(key!==c.variant.sha256){V.stop();if(V.store){pack.used=Date.now();V.store.put('packs',pack).catch(()=>{});}clip=c;key=c.variant.sha256;loading=true;const gen=generation;const img=new Image(),url=URL.createObjectURL(c.posterBlob);urls.push(url);img.onload=()=>{if(gen!==generation)return;loading=false;root=document.createElement('div');root.className='wallpaper-video';root.setAttribute('role','img');root.setAttribute('aria-label','Background: real footage, '+c.title);root.dataset.notForAds=String(c.not_for_ads===true);poster=img;root.append(img);document.getElementById('ambient')?.append(root);W.refresh();};img.onerror=()=>{dead.add(c.variant.sha256);V.stop();W.refresh();};img.src=url;return false;}
if(loading||!root)return false;
root.classList.toggle('video-night',s.night);const credit=document.querySelector('#ambient .ac-credit');if(credit){credit.textContent=V.credit(c);credit.style.opacity=s.night?'.1':'';}
if(!run||blocked){if(video){video.style.opacity='0';video.pause();if(s.policy.hard||s.reduce)release();else if(!retire)retire=setTimeout(()=>{retire=0;release();},950);}return true;}
if(video)return true;clearTimeout(retire);retire=0;
const v=video=document.createElement('video');v.muted=true;v.loop=true;v.playsInline=true;v.preload='auto';v.setAttribute('muted','');v.setAttribute('playsinline','');v.setAttribute('aria-hidden','true');v.style.opacity='0';const gen=generation;
const fail=()=>{if(gen!==generation)return;dead.add(c.variant.sha256);V.stop();W.refresh();};v.onerror=fail;v.onloadedmetadata=()=>{if(!Number.isFinite(v.duration)||v.duration<c.duration_s-.5)fail();};
// Encoder supplies a seam crossfade. Explicit endpoint also handles overlong containers.
v.ontimeupdate=()=>{if(v.currentTime>=Math.min(c.duration_s,v.duration)-1/c.variant.fps)v.currentTime=0;};
const decoded=()=>{frameID=0;if(gen!==generation||video!==v||!V.canRun(W.state()))return;clearTimeout(watchdog);V.metrics.frames++;V.metrics.choice={tier:V.tier(),codec:c.variant.codec,height:c.variant.height,kbps:c.variant.kbps};v.style.opacity='1';if(probeAt)guard.add(Math.max(0,performance.now()-probeAt-1000/c.variant.fps),performance.now());probeAt=performance.now();if(v.requestVideoFrameCallback)frameID=v.requestVideoFrameCallback(decoded);};
if(v.requestVideoFrameCallback)frameID=v.requestVideoFrameCallback(decoded);else v.onloadeddata=()=>{if(v.readyState>=2)decoded();};
const url=videoURL=URL.createObjectURL(c.videoBlob);urls.push(url);probeAt=0;v.src=url;root.append(v);watchdog=setTimeout(fail,10000);v.play().catch(fail);return true;
};
})();
