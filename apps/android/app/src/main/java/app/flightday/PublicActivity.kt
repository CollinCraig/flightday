package app.flightday
import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.view.KeyEvent
import android.view.WindowManager
import android.webkit.JavascriptInterface
import android.webkit.WebView
import org.json.JSONObject
class MainActivity : WallActivity()
open class WallActivity : Activity() {
 companion object { @Volatile var current:WallActivity?=null }
 internal fun canPresentAlarm() = activityVisible
 fun localChanged(){WallWeb.event(web,"local-schedule")}
 @Volatile private var activityVisible = false
 private var web: WebView? = null
 private var setup: SetupBridge? = null
 private var notificationResult: ((Boolean)->Unit)? = null
 fun requestNotifications(done:(Boolean)->Unit) {
  if(!AlarmDeliveryPolicy.needsNotificationRequest(android.os.Build.VERSION.SDK_INT, checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)==android.content.pm.PackageManager.PERMISSION_GRANTED)){done(true);return}
  notificationResult=done;requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),15)
 }
 private var calendarResult: ((Boolean)->Unit)? = null
 fun requestCalendar(done:(Boolean)->Unit){if(checkSelfPermission(android.Manifest.permission.READ_CALENDAR)==android.content.pm.PackageManager.PERMISSION_GRANTED){done(true);return};calendarResult=done;requestPermissions(arrayOf(android.Manifest.permission.READ_CALENDAR),14)}
 override fun onRequestPermissionsResult(code:Int,permissions:Array<out String>,results:IntArray){super.onRequestPermissionsResult(code,permissions,results);if(code==15){notificationResult?.invoke(results.firstOrNull()==android.content.pm.PackageManager.PERMISSION_GRANTED);notificationResult=null};if(code==14){calendarResult?.invoke(results.firstOrNull()==android.content.pm.PackageManager.PERMISSION_GRANTED);calendarResult=null}}
 override fun onCreate(savedInstanceState: Bundle?) {
  super.onCreate(savedInstanceState);current=this
  val engine = WebView.getCurrentWebViewPackage()?.versionName?.substringBefore('.')?.toIntOrNull() ?: 0
  if(engine < 83){setContentView(android.widget.TextView(this).apply { text="Update Android System WebView to version 83 or later to set up Flight Day alarms." });return}
  val view = WallWeb.create(this, Bridge()) { recreate() }
  web=view; setup=SetupBridge(this,view).also { it.attach() };setContentView(view);view.requestFocus()
  window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
  view.loadUrl(entryUrl(intent));LocalSchedule.clockChanged(this);Scheduler.arm(this)
 }
 private fun entryUrl(intent: Intent): String = if(intent.getBooleanExtra("demo",false)) WallWeb.url("tv", "&demo=1&space=snapshot") else WallWeb.url(if(WallWeb.isTv(this)) "tv" else "panel")
 override fun onNewIntent(intent: Intent) {
  super.onNewIntent(intent);setIntent(intent)
  if(intent.getBooleanExtra("demo",false)) web?.loadUrl(entryUrl(intent))
  else if(PublicEntry.allowed(intent.dataString)) WallWeb.event(web,"home")
 }
 override fun onStart(){super.onStart();activityVisible=true}
 override fun onStop(){activityVisible=false;super.onStop()}
 override fun onResume(){super.onResume();Scheduler.arm(this);web?.onResume();WallWeb.event(web,"resume")}
 override fun onPause(){WallWeb.event(web, "pause"); web?.onPause();super.onPause()}
 override fun onDestroy(){activityVisible=false;if(current===this)current=null;setup?.close();web?.destroy();web=null;super.onDestroy()}
 override fun dispatchKeyEvent(event: KeyEvent): Boolean {
  if(event.keyCode==KeyEvent.KEYCODE_BACK){if(activityVisible&&event.action==KeyEvent.ACTION_DOWN)WallWeb.js(web,"window.OW&&OW.data&&OW.data.contract===3&&OW.native('input',null)");if(event.action==KeyEvent.ACTION_UP)WallWeb.js(web,"if(OW.onboarding?.flow?.el?.isConnected)OW.onboarding.flow.back();else OW.native('back',null)");return true};return super.dispatchKeyEvent(event)
 }
 private fun brightness(value: Int?){runOnUiThread {window.attributes=window.attributes.apply {screenBrightness=value?.coerceIn(1,100)?.div(100f)?:WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE}}}
 inner class Bridge {
  @JavascriptInterface fun isForeground(): Boolean = activityVisible
  @JavascriptInterface fun info()=JSONObject().put("mode",if(WallWeb.isTv(this@WallActivity))"tv" else "panel").put("sdk",android.os.Build.VERSION.SDK_INT).put("model",android.os.Build.MODEL).put("version",BuildConfig.VERSION_NAME).put("rooted",false).put("flavor","public").toString()
  @JavascriptInterface fun setSchedule(json:String)=Scheduler.save(this@WallActivity,json)
  @JavascriptInterface fun getSchedule()=Scheduler.get(this@WallActivity).toString()
  @JavascriptInterface fun screenOff():String {brightness(1);runOnUiThread {window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)};return "soft"}
  @JavascriptInterface fun screenOn():String {brightness(null);return "soft"}
  @JavascriptInterface fun setBrightness(pct:Int):String {brightness(if(pct<=0)null else pct);return "window"}
  @JavascriptInterface fun getBrightness()=-1
  @JavascriptInterface fun blackout(on:Boolean)=brightness(if(on)1 else null)
  @JavascriptInterface fun keepOn(on:Boolean){runOnUiThread {if(on && (!LocalSchedule.active(this@WallActivity) || LocalSchedule.ringing(this@WallActivity)))window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)}}
  @JavascriptInterface fun nightDim(on:Boolean)=brightness(if(on)1 else null)
  @JavascriptInterface fun tvApps()=TvApps.list(this@WallActivity).toString()
  @JavascriptInterface fun tvInputs()=TvInputs.list(this@WallActivity).toString()
  @JavascriptInterface fun isHome()=TvApps.isDefaultHome(this@WallActivity)
  @JavascriptInterface fun openUrl(url:String):Boolean {if(!url.startsWith("https://"))return false;runOnUiThread {runCatching {startActivity(Intent(Intent.ACTION_VIEW,android.net.Uri.parse(url)))}};return true}
  @JavascriptInterface fun openSystemSettings(){runOnUiThread {startActivity(Intent(android.provider.Settings.ACTION_SETTINGS))}}
  @JavascriptInterface fun exitToSystemLauncher(){runOnUiThread {startActivity(Intent(android.provider.Settings.ACTION_HOME_SETTINGS))}}
  @JavascriptInterface fun exit(){runOnUiThread {finish()}}
  @JavascriptInterface fun reload(){runOnUiThread {web?.reload()}}
  @JavascriptInterface fun log(message:String){} // Do not forward web content to Android logs.
  @JavascriptInterface fun nightAudio(command:String,json:String):String {
   val args=runCatching {JSONObject(json)}.getOrElse {return "{}"}
   NightAudio.onEvent={name,payload->WallWeb.event(web,name,payload)}
   NightAudioService.command(this@WallActivity,command,args);return NightAudio.state()
  }
 }
}
