package app.flightday
import android.app.AlarmManager
import android.app.PendingIntent
import android.content.*
import org.json.JSONObject
import java.util.Calendar
/** Public schedule has no root, adb hooks, forced HOME, boot playback or bedtime triggers. */
object Scheduler {
 private const val DEFAULT="""{"offEnabled":false,"launchEnabled":false,"launch":"07:00"}"""
 fun get(context:Context)=runCatching {JSONObject(context.getSharedPreferences("schedule",0).getString("value",DEFAULT)!!)}.getOrElse {JSONObject(DEFAULT)}
 fun save(context:Context,json:String){val value=runCatching {JSONObject(json)}.getOrNull()?:return;context.getSharedPreferences("schedule",0).edit().putString("value",value.toString()).apply();arm(context)}
 fun arm(context:Context){
  val alarm=context.getSystemService(AlarmManager::class.java)
  val pending=PendingIntent.getBroadcast(context,1,Intent(context,ScheduleReceiver::class.java),PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
  alarm.cancel(pending);LocalSchedule.arm(context);if(LocalSchedule.active(context))return
  val value=get(context);if(!value.optBoolean("launchEnabled")||WallWeb.isTv(context))return
  if(android.os.Build.VERSION.SDK_INT>=31&&!alarm.canScheduleExactAlarms())return
  val parts=value.optString("launch").split(':');val hour=parts.getOrNull(0)?.toIntOrNull()?:return;val minute=parts.getOrNull(1)?.toIntOrNull()?:return
  if(hour !in 0..23||minute !in 0..59)return
  val at=Calendar.getInstance().apply {set(Calendar.HOUR_OF_DAY,hour);set(Calendar.MINUTE,minute);set(Calendar.SECOND,0);set(Calendar.MILLISECOND,0);if(timeInMillis<=System.currentTimeMillis())add(Calendar.DAY_OF_YEAR,1)}
  val open=PendingIntent.getActivity(context,1,Intent(context,MainActivity::class.java),PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
  alarm.setAlarmClock(AlarmManager.AlarmClockInfo(at.timeInMillis,open),pending)
 }
}
class ScheduleReceiver:BroadcastReceiver(){override fun onReceive(context:Context,intent:Intent){if(intent.action=="app.flightday.LOCAL_ALARM")runCatching {LocalSchedule.fire(context)};if(intent.action=="app.flightday.LOCAL_SNOOZE")runCatching {LocalSchedule.snooze(context)};if(intent.action=="app.flightday.LOCAL_UP")runCatching {LocalSchedule.up(context)};if(intent.action=="app.flightday.LOCAL_STOP")runCatching {LocalSchedule.stopAudio(context)};Scheduler.arm(context)}}
class BootReceiver:BroadcastReceiver(){override fun onReceive(context:Context,intent:Intent){
 if(intent.action in listOf(Intent.ACTION_TIMEZONE_CHANGED, Intent.ACTION_TIME_CHANGED)) LocalSchedule.clockChanged(context)
 Scheduler.arm(context)
}}
