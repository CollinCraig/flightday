package app.flightday
import android.app.*
import android.content.Context
import android.content.Intent
import android.os.IBinder
import org.json.JSONObject
/** Only explicit audio play commands start this service; never starts at boot. */
class NightAudioService:Service(){
 private var isAlarm=false
 override fun onBind(intent:Intent?):IBinder?=null
 override fun onStartCommand(intent:Intent?,flags:Int,startId:Int):Int {
  NightAudio.onIdle={stopForeground(STOP_FOREGROUND_REMOVE);stopSelf()}
  val manager=getSystemService(NotificationManager::class.java)
  manager.createNotificationChannel(NotificationChannel("night_audio","Night audio",NotificationManager.IMPORTANCE_LOW).apply {setSound(null,null);enableVibration(false)})
  val data=runCatching {JSONObject(intent?.getStringExtra("args")?:"{}")} .getOrElse {JSONObject()};val url=data.optString("url")
  if(intent?.getStringExtra("command")=="play"){isAlarm=data.optBoolean("alarm");NightAudio.alarmUsage(isAlarm)}
  val open=PendingIntent.getActivity(this,0,Intent(this,MainActivity::class.java),PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
  val stop=PendingIntent.getBroadcast(this,15,Intent(this,ScheduleReceiver::class.java).setAction(if(isAlarm)"app.flightday.LOCAL_UP" else "app.flightday.LOCAL_STOP"),PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
  startForeground(21,Notification.Builder(this,"night_audio").setSmallIcon(R.drawable.ic_flightday_mono).setContentTitle(if(isAlarm)"Flight Day alarm" else "Flight Day night audio").setContentText("Playing on this screen").setContentIntent(open).addAction(android.R.drawable.ic_media_pause,if(isAlarm)"I’m up" else "Stop",stop).setOngoing(true).build(),android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
  when(intent?.getStringExtra("command")){
   "play"->if(valid(url))NightAudio.play(this,url,data.optDouble("gain",-1.0).toFloat(),data.optLong("fadeMs",3000),data.optDouble("level",1.0).toFloat())
   "shot"->if(valid(url))NightAudio.shot(this,url,data.optLong("fadeMs",0),data.optDouble("level",1.0).toFloat())
   "stop"->{NightAudio.stop(data.optLong("fadeMs",2000));android.os.Handler(mainLooper).postDelayed({stopForeground(STOP_FOREGROUND_REMOVE);stopSelf()},data.optLong("fadeMs",2000).coerceIn(0,60000)+200)}
   "gain"->NightAudio.gain(data.optDouble("value",0.6).toFloat(),data.optLong("ms",0))
   "bedLevel"->NightAudio.bedLevel(data.optDouble("level",0.7).toFloat())
  };return START_NOT_STICKY
 }
 override fun onDestroy(){NightAudio.onIdle=null;NightAudio.stop(0);super.onDestroy()}
 companion object {
  private fun valid(url:String)=url.startsWith("asset:///web/audio/")||url.startsWith("http://")||url.startsWith("https://")
  fun command(context:Context,command:String,args:JSONObject){
   if(command=="state")return
   if(command in listOf("play","shot")&&!valid(args.optString("url")))return
   val intent=Intent(context,NightAudioService::class.java).putExtra("command",command).putExtra("args",args.toString())
   if(command in listOf("play","shot"))context.startForegroundService(intent)
   else if(JSONObject(NightAudio.state()).optBoolean("playing"))context.startService(intent)
  }
 }
}
