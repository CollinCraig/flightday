/* Cached HA sources: AccuWeather → Apple Weather → Open-Meteo. No vendor calls or integration refresh. */
(function () {
  const OW = window.OW, entities=()=> (OW.roles.get('weather')||[]).filter(id=>id!=='open_meteo');
  const label=id=>{const p=(OW.data?.provider?.reg?.[id]||OW.model.registry?.[id])?.platform;return p==='accuweather'?'AccuWeather':p==='weatherkit'?'Apple Weather':OW.data?.provider?.states?.[id]?.attributes?.friendly_name||'Home Assistant';};
  const APPLE_ATTRIBUTION='https://weatherkit.apple.com/legal-attribution.html';
  const CURRENT_AGE = 90*60000, FORECAST_AGE = 6*3600000;
  const number = value => value !== null && value !== undefined && value !== '' && ['number','string'].includes(typeof value) && Number.isFinite(Number(value)) ? Number(value) : null;
  const fresh = (at, age, now) => Number.isFinite(at) && at > 0 && at <= now + 5*60000 && now - at < age;
  const stamp = state => Date.parse(state?.last_updated); // Never use receipt/reconnect time as observation time.
  const conditions = {sunny:['clear','Sunny'],'clear-night':['clear','Clear'],cloudy:['cloudy','Cloudy'],partlycloudy:['cloudy','Partly cloudy'],rainy:['rain','Rain'],pouring:['rain','Heavy rain'],lightning:['storm','Thunderstorm'],'lightning-rainy':['storm','Thunderstorm'],snowy:['snow','Snow'],'snowy-rainy':['snow','Sleet'],fog:['cloudy','Fog'],windy:['cloudy','Windy'],'windy-variant':['cloudy','Windy'],hail:['storm','Hail'],exceptional:['cloudy','Exceptional conditions']};
  function temperature(value, from, to) {
    const n = number(value); if (n === null || !['°F','°C'].includes(from)) return null;
    return Math.round(from === to ? n : to === '°C' ? (n-32)*5/9 : n*9/5+32);
  }
  function forecast(cache, type, from, to, now) {
    if (!cache || !fresh(cache.at, FORECAST_AGE, now) || !Array.isArray(cache.rows)) return [];
    const today = new Date(now); today.setHours(0,0,0,0);
    return cache.rows.map(row => {
      if (!row || typeof row!=='object') return null;
      const t=Date.parse(/^\d{4}-\d{2}-\d{2}$/.test(row.datetime)?row.datetime+'T00:00:00':row.datetime), temp=temperature(row.temperature,cache.unit || from,to), c=conditions[row.condition];
      if (!Number.isFinite(t) || temp === null || !c || (type==='hourly' ? t < now-30*60000 || t > now+36*3600000 : t < +today || t > +today+7*86400000)) return null;
      const pop=number(row.precipitation_probability);
      return {t,temp,low:temperature(row.templow,cache.unit || from,to),condition:c[0],text:c[1],night:row.condition==='clear-night',pop:pop===null?null:OW.clamp(pop,0,100)};
    }).filter(Boolean).sort((a,b)=>a.t-b.t).slice(0,type==='hourly'?12:5);
  }
  function forecastEvidence(cache,unit){return {as_of:cache?.at,hourly:(Array.isArray(cache?.rows)?cache.rows:[]).filter(r=>r&&typeof r==='object').map(r=>({t:Date.parse(r.datetime),precip_prob:number(r.precipitation_probability),precip_mm:number(r.precipitation)==null?null:number(r.precipitation)*(['in','inches'].includes(unit)?25.4:1)})).filter(r=>Number.isFinite(r.t))};}

  // Facts are the interface for a future optional phrasing layer. Each clause keeps its evidence.
  const dayKey=t=>new Date(t).toLocaleDateString('en-CA');
  const rowDay=v=>typeof v==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(v)?v:dayKey(Date.parse(v));
  const yesterdayKey=t=>{const d=new Date(t);d.setDate(d.getDate()-1);return dayKey(+d);};
  const tempC=(v,u)=>number(v)===null?null:u==='°C'?number(v):u==='°F'?(number(v)-32)*5/9:null;
  function dailyFacts(row,{source,unit,at,now=Date.now(),hours=[],yesterday=null}={}) {
    if(!row||!fresh(at,FORECAST_AGE,now)||rowDay(row.datetime)!==dayKey(now))return null;
    const sample=OW.demo?.active?OW.demo.engine?.weather?.briefing_weather:null;
    if(sample){row={...row,...sample};yesterday={date:rowDay(sample.yesterday?.datetime),highC:tempC(sample.yesterday?.temperature,sample.yesterday?.unit)};source='Sample data';}
    const wind=number(row.wind_speed),windUnit=row.wind_speed_unit;
    return {source,at,date:dayKey(now),condition:conditions[row.condition]?.[1]||null,highC:tempC(row.temperature,unit),lowC:tempC(row.templow,unit),
      rainChance:number(row.precipitation_probability),windKmh:wind===null?null:windUnit==='km/h'?wind:windUnit==='mph'?wind*1.609344:null,uv:number(row.uv_index),
      hours:hours.map(h=>({t:Date.parse(h.datetime),rainChance:number(h.precipitation_probability)})),yesterday};
  }
  function phrases(f,unit='°F',now=Date.now()) {
    if(!['°F','°C'].includes(unit)||!f||!fresh(f.at,FORECAST_AGE,now)||f.date!==dayKey(now))return [];
    const out=[],valid=v=>typeof v==='number'&&Number.isFinite(v),display=v=>unit==='°C'?v:v*9/5+32;
    const add=(text,fields)=>out.push({text,fields,source:f.source});
    const base=[];if(f.condition)base.push(f.condition);if(valid(f.highC))base.push('high '+Math.round(display(f.highC))+'°');if(valid(f.lowC))base.push('low '+Math.round(display(f.lowC))+'°');
    if(base.length)add(base.join(', ')+'.',['condition','highC','lowC'].filter(k=>k==='condition'?!!f[k]:valid(f[k])));
    const y=f.yesterday,delta=valid(f.highC)&&valid(y?.highC)&&y.date===yesterdayKey(now)?(f.highC-y.highC)*(unit==='°C'?1:1.8):null;
    const rain=valid(f.rainChance)&&f.rainChance>=50&&f.rainChance<=100;
    if(rain){const wet=(f.hours||[]).filter(h=>valid(h.t)&&h.t>=now&&dayKey(h.t)===f.date&&valid(h.rainChance)&&h.rainChance>=50&&h.rainChance<=100).sort((a,b)=>a.t-b.t)[0];add((wet?'Rain likely after '+OW.fmt.hm(wet.t):'Rain likely today')+'; take an umbrella.',wet?['rainChance','hours']:['rainChance']);}
    else if(valid(f.windKmh)&&f.windKmh>=30)add('Windy today.',['windKmh']);
    else if(valid(f.uv)&&f.uv>=6&&f.uv<=30)add('UV is high; use sun protection.',['uv']);
    else if(valid(f.highC)&&f.highC<=7)add('Take a coat.',['highC']);
    else if(valid(f.highC)&&f.highC<=16)add('Grab a jacket.',['highC']);
    else if(delta!==null&&Math.abs(delta)>=5-1e-9)add(Math.round(Math.abs(delta))+'° '+(delta<0?'colder':'warmer')+' than yesterday.',['highC','yesterday']);
    else if(valid(f.rainChance)&&f.rainChance>=0&&f.rainChance<20)add('No rain coat needed.',['rainChance']);
    // A comparison is included on line one when a higher priority advice wins line two.
    if(delta!==null&&Math.abs(delta)>=5-1e-9&&out.length>1&&!out[1].fields.includes('yesterday')){out[0].text=out[0].text.replace(/\.$/,';')+' '+Math.round(Math.abs(delta))+'° '+(delta<0?'colder':'warmer')+' than yesterday.';out[0].fields.push('yesterday');}
    return out.slice(0,2);
  }
  function briefingHTML(w){
    const lines=phrases(w?.briefingWeather,w?.temperatureUnit||'°F',OW.nowMs());if(!lines.length)return '';
    const apple=lines.some(l=>l.source==='Apple Weather'),credit=OW.demo?.active?'Sample data':apple?'<button type="button" class="apple-weather-credit" data-focus data-fid="brief-day-credit" data-act="weather.attribution" data-arg="'+APPLE_ATTRIBUTION+'" aria-label="Apple Weather attribution"><img src="img/apple-weather-light.png" alt="Apple Weather"></button>':OW.esc(w.briefingWeather.source||'');
    return '<div class="briefing-weather">'+lines.map(l=>'<div>'+OW.esc(l.text)+'</div>').join('')+'<small>'+credit+'</small></div>';
  }
  OW.briefingWeather={dailyFacts,phrases,html:briefingHTML,dayKey,yesterdayKey};
  function credit(w) {
    if (!w) return '';
    if (OW.demo?.active) return 'Sample data';
    const primary=w.source || 'Open-Meteo', extras=[];
    if (w.hours?.length && w.hoursSource && w.hoursSource!==primary) extras.push('hourly: '+w.hoursSource);
    if (w.high!=null && w.dailySource && w.dailySource!==primary) extras.push('high/low: '+w.dailySource);
    if (w.feels!=null && w.feelsSource && w.feelsSource!==primary) extras.push('feels like: '+w.feelsSource);
    if (OW.rainNowcast?.visible(w) && w.nowcast?.source && w.nowcast.source!==primary) extras.push('rain: '+w.nowcast.source);
    return [primary,...extras].join(' · ');
  }
  OW.weatherSource = {get entity(){return entities()[0]||null;},get appleEntity(){return entities().find(id=>label(id)==='Apple Weather')||null;},get entities(){return entities();},appleAttribution:APPLE_ATTRIBUTION,
    usesApple:w=>!!w&&(w.source==='Apple Weather'||(w.hours?.length>0&&w.hoursSource==='Apple Weather')||(w.high!=null&&w.dailySource==='Apple Weather')||(w.feels!=null&&w.feelsSource==='Apple Weather')),currentAge:CURRENT_AGE,forecastAge:FORECAST_AGE,number,stamp,fresh,credit,forecastEvidence,
    select({base,states={},forecasts={},connected=false,units='f',now=Date.now()}) {
      const unit=units==='c'?'°C':'°F';
      // Do not mix a previous unit's cached fallback with newly converted HA data.
      let w=base && (!base.temperatureUnit || base.temperatureUnit===unit) ? {...base,hours:(base.hours||[]).filter(h=>h.t>=now-30*60000),source:'Open-Meteo',hoursSource:'Open-Meteo',dailySource:'Open-Meteo',feelsSource:'Open-Meteo',feelsLabel:'Feels like'} : null;
      if (!connected) return w;
      // Layer lower priority first. Missing sections retain their own credited fallback.
      for (const [entity,name] of entities().slice().reverse().map(id=>[id,label(id)])) {
        const state=states[entity], a=state?.attributes || {}, at=stamp(state), c=conditions[state?.state];
        const temp=temperature(a.temperature,a.temperature_unit,unit);
        if (!c || temp===null || !fresh(at,CURRENT_AGE,now)) continue;
        const cache=forecasts[entity] || (entity===entities()[0]?forecasts:{});
        const hours=forecast(cache.hourly,'hourly',a.temperature_unit,unit,now),days=forecast(cache.daily,'daily',a.temperature_unit,unit,now);
        const today=days.find(d=>new Date(d.t).toDateString()===new Date(now).toDateString());
        const sensor=entity===entities()[0]?states[OW.roles.get('weather_feels_like')]:null;
        const realfeel=fresh(stamp(sensor),CURRENT_AGE,now)?temperature(sensor?.state,sensor?.attributes?.unit_of_measurement,unit):null;
        const apparent=realfeel ?? temperature(a.apparent_temperature,a.temperature_unit,unit);
        w={unit:'°',high:null,low:null,feels:null,note:'',sunrise:null,sunset:null,alert:null,hours:[],...w,
          source:name,temperatureUnit:unit,temp,condition:c[0],text:c[1],at,observedAt:at,stale:false,night:state.state==='clear-night'};
        if(apparent!==null){w.feels=apparent;w.feelsLabel=name==='AccuWeather'?'RealFeel':'Feels like';w.feelsSource=name;}
        if(hours.length){const evidence=forecastEvidence(cache.hourly,a.precipitation_unit);w.hours=hours;w.hoursSource=name;w.forecastAt=evidence.as_of;w.forecastHours=evidence.hourly;}
        if(today){w.high=today.temp;w.low=today.low;w.dailySource=name; const row=cache.daily.rows.find(r=>rowDay(r.datetime)===dayKey(now)); w.briefingWeather=dailyFacts(row,{source:name,unit:cache.daily.unit||a.temperature_unit,at:cache.daily.at,now,hours:fresh(cache.hourly?.at,FORECAST_AGE,now)?cache.hourly.rows:[]});}
        w.summary=c[1]+(w.night?' tonight':' today')+(w.high!==null?', '+w.high+'°':'');
        w.note='';
      }
      return w;
    },
    range(w) { return [w?.high!=null ? 'high '+w.high+'°' : '', w?.low!=null ? 'low '+w.low+'°' : ''].filter(Boolean).join(' · '); },
    feel(w) { return w?.feels!=null ? (w.feelsLabel || 'Feels like')+' '+w.feels+'°' : ''; },
    remember(previous, rows, now=Date.now(), unit) {
      if (!Array.isArray(rows)) return null;
      // Identical cached HA payloads never become fresh just because a screen reconnects.
      return previous && previous.unit===unit && JSON.stringify(previous.rows)===JSON.stringify(rows) ? previous : {at:now,rows,unit};
    },
  };
})();
