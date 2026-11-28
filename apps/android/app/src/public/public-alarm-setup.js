/* Public Android alarm setup. Installed only by the public flavor. */
(function(){
'use strict';
const O=window.OW,N=O.onboardingNative,C=window.FlightDaySetup;if(!N||!C)return;
let serial=0;const pending=new Map(),previous=C.onmessage;
C.onmessage=e=>{let m;try{m=JSON.parse(e.data);}catch(_){return previous(e);}const done=pending.get(m.id);if(done){pending.delete(m.id);done(m.data);}else previous(e);};
function rpc(method){return new Promise(resolve=>{const id='alarmsetup_'+(++serial);pending.set(id,resolve);C.postMessage(JSON.stringify({id,method}));});}
const render=O.onboarding.Flow.prototype.render;
async function permissions(flow,box){
 const p=await N.permissions();if(!box.isConnected)return;box.replaceChildren();
 const text=document.createElement('p');text.setAttribute('role','status');text.textContent=(p.exactAlarm?'Precise wake times are allowed.':'Precise wake times are off. Allow Alarms & reminders in Android Settings.')+' '+(p.notifications?'Alarm notifications are on.':'Notifications are off. The alarm notification and background alarm screen won’t appear. Allow notifications in Android Settings to restore them.')+' '+(p.fullScreen?'Full-screen alarms are allowed.':'Full-screen alarms are off. Allow full-screen alerts to show the alarm screen while locked; otherwise use the alarm notification.');box.append(text);
 function button(label,method){const b=document.createElement('button');b.dataset.focus='';b.textContent=label;b.onclick=async()=>{await rpc(method);await permissions(flow,box);};box.append(b);}
 if(!p.notifications){const note=document.createElement('p');note.textContent='Allow notifications so Flight Day can show your alarm and its Snooze and I’m up controls, even when the app is closed.';box.append(note);button('Allow alarm notifications','requestNotifications');button('Open notification settings','notificationSettings');}
 if(!p.fullScreen)button('Allow full-screen alarms','requestFullScreen');
 if(!p.exactAlarm)button('Allow precise wake times','requestExactAlarm');
}
O.onboarding.Flow.prototype.render=function(){const result=render.apply(this,arguments);if(this.step===7){const box=document.createElement('aside');box.setAttribute('aria-label','Alarm permissions');this.el.querySelector('.ob-page')?.append(box);permissions(this,box).catch(()=>{box.textContent='Open Android Settings to check alarm permissions.';});}return result;};
// Replace the old after-setup exact-alarm button with live status on granted devices.
const act=O.onboarding.Flow.prototype.act;
O.onboarding.Flow.prototype.act=async function(id){const result=await act.call(this,id);if(id==='home'&&this.nativeOffers&&this.el.isConnected){const p=await N.permissions();for(const b of this.el.querySelectorAll('button'))if(b.textContent==='Allow precise wake times'&&p.exactAlarm){const status=document.createElement('p');status.textContent='Precise wake times are allowed.';b.replaceWith(status);}}return result;};
window.addEventListener('focus',()=>{const f=O.onboarding.flow;if(f?.step===7&&f.el?.isConnected)f.render();});
})();
// Native armedAt, rather than a weekly projection, controls public status copy.
(function(){
 const O=window.OW,S=O.standalone,N=O.onboardingNative;if(!S||!N)return;
 S.nativeArmed=false;
 const publish=S.Provider.prototype.publish;
 S.Provider.prototype.publish=function(){return publish.apply(this,arguments);};
 let refreshing=false;
 async function refresh(){if(refreshing||!S.active())return;refreshing=true;try{const p=await N.permissions();S.nativeArmed=!!(p.exactAlarm&&p.armedAt>0);S.provider?.publish();}finally{refreshing=false;}}
 const render=O.onboarding.Flow.prototype.render;
 O.onboarding.Flow.prototype.render=function(){const result=render.apply(this,arguments);if(this.standalone&&this.step===8){const h=this.el.querySelector('h1');h.textContent='Checking alarm status…';N.permissions().then(p=>{if(!h.isConnected)return;h.textContent=p.exactAlarm&&p.armedAt>0?'Done. Alarm armed · Solo flight':'Alarm not armed. Open Wake times and allow Alarms & reminders in Android Settings.';});}return result;};
 setInterval(()=>refresh().catch(()=>{S.nativeArmed=false;}),1000);
 O.onNative?.(name=>{if(['resume','local-schedule'].includes(name))refresh().catch(()=>{});});
})();
