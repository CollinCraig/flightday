/* FD-W night-safety and identity guards. Files only; no device, HA or network calls. */
const fs=require('node:fs'),assert=require('node:assert/strict'),path=require('node:path');let count=0;
const read=p=>fs.readFileSync(p,'utf8'),res='android/app/src/main/res/';
function test(name,fn){fn();count++;console.log('PASS',name);}
const gradle=read('android/app/build.gradle.kts');
function gradleValue(key,body=gradle){const groovy=body.match(new RegExp('\\b'+key+'\\s+[\"\']([^\"\'\\n]+)[\"\']'))?.[1];if(groovy)return groovy;const raw=body.match(new RegExp('\\b'+key+'\\s*=\\s*("[^"\\n]+"|[A-Za-z_][A-Za-z0-9_]*)'))?.[1];assert(raw,'Missing Gradle '+key);if(raw.startsWith('"'))return raw.slice(1,-1);const value=gradle.match(new RegExp('\\bval\\s+'+raw+'\\s*=\\s*"([^"\\n]+)"'))?.[1];assert(value,'Unresolved Gradle '+key);return value;}
const walk=p=>fs.existsSync(p)?fs.readdirSync(p,{withFileTypes:true}).flatMap(e=>e.isDirectory()?walk(path.join(p,e.name)):[path.join(p,e.name)]):[];

test('Android 12+ uses a black splash and real transparent icon/branding resources',()=>{
 const s=read(res+'values-v31/themes.xml');for(const key of ['windowSplashScreenBackground','windowSplashScreenIconBackgroundColor','statusBarColor','navigationBarColor'])assert(s.includes('android:'+key+'">@android:color/black</item>'));
 for(const key of ['windowSplashScreenAnimatedIcon','windowSplashScreenBrandingImage'])assert(s.includes('android:'+key+'">@drawable/splash_transparent</item>'));assert(!s.includes('@mipmap/'));assert(!s.includes('ic_launcher'));assert.match(s,/windowSplashScreenAnimationDuration">0</);
});
test('The transparent drawable and the activity/WebView handoff contain no brand flash',()=>{
 const shape=read(res+'drawable/splash_transparent.xml');assert.match(shape,/android:color="#00000000"/);assert(!/<bitmap|<animated-vector|<vector/.test(shape));
 const base=read(res+'values/themes.xml');assert.match(base,/name="Theme.Wall" parent="Theme.Wall.Base"/);assert.match(base,/windowBackground">@android:color\/black/);assert.match(base,/colorBackground">@android:color\/black/);assert.match(base,/windowFullscreen">true/);const sources=['android/app/src/main/java','android/app/src/house/java'].flatMap(walk).filter(f=>/(?:WallWeb|PublicWeb)\.kt$/.test(f));assert(sources.length);for(const file of sources)assert.match(read(file),/web.setBackgroundColor\(Color.BLACK\)/);
});
const publicId='app.flightday';
const publicPath='android/app/src/public/AndroidManifest.xml',housePath='android/app/src/house/AndroidManifest.xml';
const houseFlavor=['android/app/src/house/flavor.gradle.kts','android/app/src/house/flavor.gradle'].find(p=>fs.existsSync(p));
const houseId=houseFlavor?gradleValue('applicationId',read(houseFlavor)):!fs.existsSync(publicPath)?gradleValue('applicationId'):null;
const xmlBody=xml=>xml.replace(/<!--[\s\S]*?-->/g,'');
function assertHouse(xml,identity){
 const m=xmlBody(xml);assert.equal(identity,houseId);
 const resolve=name=>name.startsWith('.')?identity+name:name.includes('.')?name:identity+'.'+name;
 const components=[...m.matchAll(/<(activity-alias|activity|service|receiver)\b([^>]+)>/g)].map(x=>[x[1],resolve(x[2].match(/android:name="([^"]+)"/)[1])]).sort();
 assert.deepEqual(components,[...['WeatherActivity','MainActivity','TvActivity'].map(n=>['activity',houseId+'.'+n]),['activity-alias',houseId+'.TvHome'],...['TakeoverService','AmbientDreamService'].map(n=>['service',houseId+'.'+n]),...['BootReceiver','ScheduleReceiver','ConfigReceiver'].map(n=>['receiver',houseId+'.'+n])].sort());
 assert.deepEqual([...m.matchAll(/android:scheme="([^"]+)"/g)].map(x=>x[1]),['omarchywall']);
 assert(m.includes('android:targetActivity=".TvActivity"')||m.includes('android:targetActivity="'+houseId+'.TvActivity"'));
 for(const name of ['BIND_ACCESSIBILITY_SERVICE','BIND_DREAM_SERVICE','DUMP'])assert(m.includes('android:permission="android.permission.'+name+'"'));
 for(const action of ['RELOAD_CONFIG','WAKE'])assert(m.includes('android:name="'+houseId+'.'+action+'"'));
 for(const label of ['app_name','dream_name','takeover_name'])assert(m.includes('android:label="@string/'+label+'"'));
 assert.match(m,/android:resource="@xml\/takeover"/);assert.match(m,/android.intent.category.HOME/);assert.match(m,/android.intent.category.LEANBACK_LAUNCHER/);
}
test('Public namespace and application id are app.flightday with its own safe components',()=>{
 if(!fs.existsSync(publicPath))return;
 assert.equal(gradleValue('namespace'),publicId);assert.equal(gradleValue('applicationId'),publicId);
 const pub=xmlBody(read(publicPath));for(const name of ['MainActivity','WeatherActivity','NightAudioService','AmbientDreamService'])assert(pub.includes('android:name=".'+name+'"'));
 assert.match(pub,/android:scheme="flightday"/);
 // A legacy-scheme compatibility alias is optional in public; it is mandatory and exact in house.
 if(houseId)assert(!pub.includes(houseId));for(const name of ['BIND_ACCESSIBILITY_SERVICE','TakeoverService','ConfigReceiver','RELOAD_CONFIG'])assert(!pub.includes(name));
});
test('House retains its exact legacy package, components, labels, HOME and adb/deep-link hooks',()=>{
 if(fs.existsSync(housePath)){
  const flavor=read(fs.existsSync('android/app/src/house/flavor.gradle.kts')?'android/app/src/house/flavor.gradle.kts':'android/app/src/house/flavor.gradle');
  assertHouse(read(housePath),gradleValue('applicationId',flavor));
  const strings=read(res+'values/strings.xml')+walk('android/app/src/house/res/values').filter(p=>p.endsWith('.xml')).map(read).join('');const labels=Object.fromEntries([...strings.matchAll(/<string name="([^"]+)">([^<]*)<\/string>/g)].map(m=>[m[1],m[2]]));
  assert.equal(labels.app_name,'Flight Day');assert.equal(labels.dream_name,'Flight Day — Ambient');assert.equal(labels.takeover_name,'Flight Day — keep as home screen');
 }else if(!fs.existsSync(publicPath))assertHouse(read('android/app/src/main/AndroidManifest.xml'),gradleValue('applicationId'));
});
test('House guard rejects renamed components, aliases, permissions, labels and schemes',()=>{
 if(!fs.existsSync(housePath))return;const m=read(housePath);
 for(const [from,to]of [['MainActivity','OtherActivity'],['TvHome','OtherHome'],['targetActivity="'+houseId+'.TvActivity','targetActivity="'+houseId+'.OtherTv'],['BIND_ACCESSIBILITY_SERVICE','OTHER_PERMISSION'],['BIND_DREAM_SERVICE','OTHER_DREAM'],['android.permission.DUMP','android.permission.INTERNET'],[houseId+'.RELOAD_CONFIG',houseId+'.OTHER_CONFIG'],['@string/takeover_name','@string/other_name'],['android:scheme="omarchywall"','android:scheme="flightday"']])assert.throws(()=>assertHouse(m.replaceAll(from,to),houseId),from);
 assert.throws(()=>assertHouse(m,publicId));
});
test('All native/Web product copy is Flight Day, while Linux and wallpaper attribution remain',()=>{
 const strings=read(res+'values/strings.xml');for(const key of ['app_name','dream_name'])assert.match(strings,new RegExp('<string name="'+key+'">Flight Day(?:[^<]*)</string>'));assert(!strings.includes('Omarchy Wall'));assert.match(read('web/index.html'),/<title>Flight Day<\/title>/);assert.match(read('web/js/app.js'),/Settings — Flight Day/);
 const walk=p=>fs.readdirSync(p,{withFileTypes:true}).flatMap(e=>e.isDirectory()?walk(path.join(p,e.name)):[path.join(p,e.name)]);
 for(const f of walk('web').filter(f=>/\.(js|css|json|html)$/.test(f)&&f!=='web/house.local.json'))assert(!read(f).includes('Omarchy Wall'),f);
 // The public demo removed the legacy hardcoded demo machine row; retain real Linux/source attribution guards.
 assert(!read('web/js/bgsets.js').includes('Omarchy wallpaper'));if(fs.existsSync('web/house-wallpapers.local.js'))assert(read('web/house-wallpapers.local.js').includes('Omarchy wallpaper'));assert(read('web/js/app.js').includes('a daily brief written on Omarchy'));
});
test('Adaptive icons use the approved 66% foreground and same-grid mono layer',()=>{
 const v26=read(res+'mipmap-anydpi-v26/ic_launcher.xml'),v33=read(res+'mipmap-anydpi-v33/ic_launcher.xml');for(const s of [v26,v33]){assert(s.includes('@drawable/ic_flightday_background'));assert(s.includes('@drawable/ic_rocket_fg'));}assert(!v26.includes('<monochrome'));assert(v33.includes('<monochrome'));assert(v33.includes('@drawable/ic_flightday_mono'));
 for(const f of ['ic_rocket_fg.xml','ic_flightday_mono.xml']){const s=read(res+'drawable/'+f);assert.match(s,/viewportWidth="1024"/);assert.match(s,/pivotX="512"/);assert.match(s,/scaleX=".66"/);assert.match(s,/scaleY=".66"/);}assert.match(read(res+'drawable/ic_flightday_mono.xml'),/translateX="122"/);assert.match(read(res+'values/colors.xml'),/icon_bg">#0A0E1A/);
});
test('The icon derives its sun, ascent and craft from the approved master geometry',()=>{
 const source=read('design/brand/flightday-app-icon-1024.svg'),fg=read(res+'drawable/ic_rocket_fg.xml');for(const d of ['M388.4 598.8 A148 148 0 0 1 684.4 598.8 Z','M255.2 584 C255.2 391.6 425.4 236.2 699.2 206.6']){assert(source.includes(d));assert(fg.includes(d));}assert(fg.includes('strokeWidth="51.8"'));assert(!fg.includes('M47,71 L54,88'));assert(read(res+'drawable/ic_flightday_background.xml').includes('M0 608H1024'));
});
test('No fake build row; optional briefing verdict keeps existing wire names stable',()=>{
 const usage=read('web/js/usage.js'),app=read('web/js/app.js');assert(!usage.includes('panel app build'));assert(!usage.includes("th('m1'"));assert(usage.includes("schema: 'omarchy-wall.usage/1'"));assert(usage.includes('mock: true'));assert(app.includes('window.OmarchyNative'));assert(read('web/data.js').includes('omarchy_wall'));assert(!app.includes('>Debrief<'));assert(app.includes('Show Go/No-Go'));assert(read('web/js/go-no-go.js').includes('function evaluate(input)'));assert(read('web/js/smart-comfort.js').includes('Rooms'));
});
console.log(count+' rename/night-safety checks passed; source acceptance is separate from device cold-start acceptance.');
