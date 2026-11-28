package app.flightday

import android.app.*
import android.content.Context
import android.content.Intent
import android.os.Build

internal object AlarmPresentation {
    fun allowed(ctx: Context): Boolean = AlarmDeliveryPolicy.fullScreenAllowed(Build.VERSION.SDK_INT, Build.VERSION.SDK_INT < 34 || ctx.getSystemService(NotificationManager::class.java).canUseFullScreenIntent())
    fun show(ctx: Context) {
        if (!allowed(ctx) || !LocalSchedule.ringing(ctx)) return
        // SystemUI owns background/locked launches. Waking the screen here races its FSI
        // decision, and a rejected startActivity can leave an uncreated task record.
        val visible = WallActivity.current?.canPresentAlarm() == true
        val locked = ctx.getSystemService(KeyguardManager::class.java).isKeyguardLocked
        val interactive = ctx.getSystemService(android.os.PowerManager::class.java).isInteractive
        if (AlarmSurfacePolicy.directLaunch(visible, locked, interactive))
            ctx.startActivity(ringingIntent(ctx))
    }
    private fun ringingIntent(ctx: Context): Intent {
        val alarm = LocalSchedule.load(ctx)?.optJSONObject("alarm")
        val key = AlarmSurfacePolicy.occurrenceKey(alarm?.optString("alarm_id") ?: "", alarm?.optString("launch_at") ?: "")
        return Intent(ctx, RingingActivity::class.java)
            .setData(android.net.Uri.Builder().scheme("flightday").authority("ring").appendPath(key).build())
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
    }
    fun dismiss(ctx: Context) {
        AlarmSurfacePolicy.dismiss(
            stopPlayback = { NightAudioService.command(ctx, "stop", org.json.JSONObject()) },
            finishActivity = { RingingActivity.dismiss() },
            removeTasks = {
                // Also removes INITIALIZING/app=null records with no Activity instance.
                ctx.getSystemService(ActivityManager::class.java).appTasks.forEach { task ->
                    if (task.taskInfo.baseIntent.component?.className == RingingActivity::class.java.name)
                        task.finishAndRemoveTask()
                }
            },
            cancelNotification = { ctx.getSystemService(NotificationManager::class.java).cancel(AlarmDeliveryPolicy.notificationId) }
        )
    }
    fun notification(ctx: Context): Notification {
        val manager = ctx.getSystemService(NotificationManager::class.java)
        // A distinct channel migrates devices that already have the LOW night-audio channel.
        manager.createNotificationChannel(NotificationChannel(AlarmDeliveryPolicy.channel, "Wake alarms", NotificationManager.IMPORTANCE_HIGH).apply {
            setSound(null, null); enableVibration(true); lockscreenVisibility = Notification.VISIBILITY_PUBLIC
        })
        val options = ActivityOptions.makeBasic().apply {
            if (Build.VERSION.SDK_INT >= 35) setPendingIntentCreatorBackgroundActivityStartMode(ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED)
        }.toBundle()
        val open = PendingIntent.getActivity(ctx, 21, ringingIntent(ctx),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE, options)
        fun action(code: Int, name: String) = PendingIntent.getBroadcast(ctx, code,
            Intent(ctx, ScheduleReceiver::class.java).setAction("app.flightday.LOCAL_$name"),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(ctx, AlarmDeliveryPolicy.channel).setSmallIcon(R.drawable.ic_flightday_mono)
            .setContentTitle("Flight Day alarm").setContentText("Time for liftoff")
            .setCategory(Notification.CATEGORY_ALARM).setPriority(Notification.PRIORITY_HIGH)
            .setVisibility(Notification.VISIBILITY_PUBLIC).setOngoing(true).setOnlyAlertOnce(true)
            .setContentIntent(open).apply { if (allowed(ctx)) setFullScreenIntent(open, true) }
            .addAction(android.R.drawable.ic_media_pause, "Snooze · 5 min", action(16, "SNOOZE"))
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "I’m up", action(15, "UP")).build()
    }
}

/** A native alarm surface remains usable before WebView loads or while locked. */
class RingingActivity : Activity() {
    companion object {
        @Volatile var current: RingingActivity? = null
        fun dismiss() { current?.let { activity -> activity.runOnUiThread { activity.finishAndRemoveTask() } } }
    }
    override fun onCreate(state: android.os.Bundle?) {
        super.onCreate(state); current = this
        if (!LocalSchedule.ringing(this)) { finishAndRemoveTask(); return }
        applyLockScreen()
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        volumeControlStream = android.media.AudioManager.STREAM_ALARM
        val layout = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.VERTICAL; gravity = android.view.Gravity.CENTER
            setPadding(32, 32, 32, 32)
        }
        layout.addView(android.widget.TextView(this).apply { text = "Flight Day · Time for liftoff"; textSize = 28f })
        fun button(label: String, action: () -> Unit) { layout.addView(android.widget.Button(this).apply {
            text = label; setOnClickListener { action() }
        }) }
        button("Snooze · 5 minutes") { LocalSchedule.snooze(this) }
        button("I’m up") { LocalSchedule.up(this); startActivity(Intent(this, MainActivity::class.java)) }
        setContentView(layout)
    }
    private fun applyLockScreen() {
        setShowWhenLocked(AlarmDeliveryPolicy.showWhenLocked)
        setTurnScreenOn(AlarmDeliveryPolicy.turnScreenOn)
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent); setIntent(intent)
        if (!LocalSchedule.ringing(this)) finishAndRemoveTask() else applyLockScreen()
    }
    override fun onResume() {
        super.onResume()
        if (!LocalSchedule.ringing(this)) finishAndRemoveTask() else applyLockScreen()
    }
    override fun onDestroy() { if (current === this) current = null; super.onDestroy() }
}
