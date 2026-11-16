// User policy: brightness may ramp, light colour must remain at the warmest request.
// 2200K requests clamp to the kitchen hardware's observed minimum around 2700K.
export const WARM_KELVIN=2200;
export function withWarmLights(scripts) {
 const out=structuredClone(scripts);
 function walk(o){
  if(!o||typeof o!=='object')return;
  // A historical scene may contain a cooler colour. Restore only the saved on/off + brightness path.
  if(Array.isArray(o.then)&&o.then.some(s=>s.action==='scene.turn_on'&&s.target?.entity_id==='scene.launch_pre')&&Array.isArray(o.else)){
   o.if='{{ true }}';o.then=o.else;delete o.else;o.alias='Restore saved light levels, keeping the warmest colour';
  }
  if(o.action==='light.turn_on'&&o.data){
   if('color_temp_kelvin'in o.data||'color_temp'in o.data||'kelvin'in o.data){
    delete o.data.color_temp;delete o.data.kelvin;o.data.color_temp_kelvin=WARM_KELVIN;
   }
  }
  for(const[k,v]of Object.entries(o)){
   if(k==='to_kelvin'&&(typeof v==='number'||typeof v==='string'))o[k]=WARM_KELVIN;
   else walk(v);
  }
 }
 walk(out);return out;
}
