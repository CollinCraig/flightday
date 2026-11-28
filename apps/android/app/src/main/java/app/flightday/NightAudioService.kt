package app.flightday

import android.app.*
import android.content.Context
import android.content.Intent
import android.media.*
import android.os.IBinder
import java.net.URL
import org.json.JSONObject

/** Public-only foreground playback. Alarm focus belongs to the service, not individual voices. */
class NightAudioService : Service() {
    private var isAlarm = false
    private var focus: AudioFocusRequest? = null
    private var fallback: Ringtone? = null
    private val audio by lazy { getSystemService(AudioManager::class.java) }
    override fun onBind(intent: Intent?): IBinder? = null
    private fun alarmFocus() {
        if (focus != null) return
        val request = AudioFocusRequest.Builder(AlarmDeliveryPolicy.focusGain)
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AlarmDeliveryPolicy.usage)
                .setContentType(AlarmDeliveryPolicy.contentType).build())
            .setAcceptsDelayedFocusGain(false).setOnAudioFocusChangeListener { change ->
                if (change == AudioManager.AUDIOFOCUS_LOSS) { NightAudio.stop(0); fallback?.stop() }
            }.build()
        focus = request
        audio.requestAudioFocus(request)
    }
    private fun fallbackTone() {
        if (!isAlarm || fallback != null) return
        NightAudio.stop(0)
        fallback = RingtoneManager.getRingtone(this, RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM))?.apply {
            audioAttributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
            isLooping = true; play()
        }
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null && !LocalSchedule.ringing(this)) { stopSelf(); return START_NOT_STICKY }
        val recovering = intent == null && LocalSchedule.ringing(this)
        val data = runCatching { JSONObject(intent?.getStringExtra("args") ?: "{}") }.getOrElse { JSONObject() }
        if (recovering) data.put("url", "asset:///web/audio/morning.m4a").put("gain", 1).put("fadeMs", 1000).put("alarm", true)
        val command = if (recovering) "play" else intent?.getStringExtra("command")
        val url = data.optString("url")
        if (command in listOf("play", "shot") && LocalSchedule.active(this) &&
            (data.optBoolean("alarm") || url.endsWith("morning.m4a") || url.endsWith("flightday-sting.m4a")) && !LocalSchedule.ringing(this)) {
            stopSelf(); return START_NOT_STICKY
        }
        val wasAlarm = isAlarm
        if (command == "play" && data.optBoolean("alarm")) isAlarm = true
        NightAudio.onIdle = { if (!isAlarm) { stopForeground(STOP_FOREGROUND_REMOVE); stopSelf() } }
        NightAudio.onAlarmError = { fallbackTone() }
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel("night_audio", "Night audio", NotificationManager.IMPORTANCE_LOW).apply { setSound(null, null) })
        val notification = if (isAlarm) AlarmPresentation.notification(this) else {
            val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            val stop = PendingIntent.getBroadcast(this, 15, Intent(this, ScheduleReceiver::class.java).setAction("app.flightday.LOCAL_STOP"), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            Notification.Builder(this, "night_audio").setSmallIcon(R.drawable.ic_flightday_mono)
                .setContentTitle("Flight Day night audio").setContentIntent(open)
                .addAction(android.R.drawable.ic_media_pause, "Stop", stop).setOngoing(true).build()
        }
        if (isAlarm && !wasAlarm) manager.cancel(AlarmDeliveryPolicy.notificationId)
        startForeground(AlarmDeliveryPolicy.notificationId, notification, android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        if (isAlarm && !wasAlarm) AlarmPresentation.show(this)
        if (isAlarm) { if (!wasAlarm) NightAudio.stop(0); NightAudio.alarmUsage(true); alarmFocus() }
        else NightAudio.alarmUsage(false)
        when (command) {
            "play" -> if (valid(url) && fallback == null) NightAudio.play(this, url, data.optDouble("gain", -1.0).toFloat(), data.optLong("fadeMs", 3000), data.optDouble("level", 1.0).toFloat())
            "shot" -> if (valid(url) && fallback == null) NightAudio.shot(this, url, data.optLong("fadeMs", 0), data.optDouble("level", 1.0).toFloat())
            "stop" -> { NightAudio.stop(0); fallback?.stop(); fallback = null; focus?.let { audio.abandonAudioFocusRequest(it) }; focus = null; isAlarm = false; stopForeground(STOP_FOREGROUND_REMOVE); stopSelf() }
            "gain" -> NightAudio.gain(data.optDouble("value", 0.6).toFloat(), data.optLong("ms", 0))
            "bedLevel" -> NightAudio.bedLevel(data.optDouble("level", 0.7).toFloat())
        }
        return if (isAlarm) START_STICKY else START_NOT_STICKY
    }
    override fun onDestroy() {
        NightAudio.onIdle = null; NightAudio.onAlarmError = null; NightAudio.stop(0)
        fallback?.stop(); fallback = null; focus?.let { audio.abandonAudioFocusRequest(it) }; focus = null; isAlarm = false; NightAudio.alarmUsage(false); super.onDestroy()
    }
    companion object {
        internal fun valid(url: String) = url.startsWith("asset:///web/audio/") ||
            runCatching { NetProxy.allowsTarget(URL(url)) }.getOrDefault(false)
        fun command(context: Context, command: String, args: JSONObject) {
            if (command == "state") return
            if (command in listOf("play", "shot") && !valid(args.optString("url"))) return
            if (command in listOf("play", "shot") && LocalSchedule.active(context) &&
                (args.optBoolean("alarm") || args.optString("url").endsWith("morning.m4a") || args.optString("url").endsWith("flightday-sting.m4a")) && !LocalSchedule.ringing(context)) return
            val intent = Intent(context, NightAudioService::class.java).putExtra("command", command).putExtra("args", args.toString())
            if (command in listOf("play", "shot")) context.startForegroundService(intent)
            else if (command == "stop") context.stopService(Intent(context, NightAudioService::class.java))
            else if (JSONObject(NightAudio.state()).optBoolean("playing")) context.startService(intent)
        }
    }
}
