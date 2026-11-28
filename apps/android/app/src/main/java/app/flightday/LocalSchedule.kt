package app.flightday

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant

/** One-device store and exact-alarm safety net. No private house changes. */
object LocalSchedule {
    private val days = listOf("mon", "tue", "wed", "thu", "fri", "sat", "sun")
    private val time = Regex("([01]\\d|2[0-3]):[0-5]\\d")
    private fun prefs(ctx: Context) = ctx.getSharedPreferences("local_core_v1", Context.MODE_PRIVATE)
    fun load(ctx: Context): JSONObject? = prefs(ctx).getString("schedule", null)?.let { validate(JSONObject(it)) }
    fun active(ctx: Context) = prefs(ctx).getBoolean("active", false)
    fun validate(record: JSONObject): JSONObject {
        require(record.getInt("version") == 1); record.getBoolean("enabled")
        val rows = record.getJSONArray("days"); require(rows.length() == 7)
        for (i in 0..6) {
            val row = rows.getJSONObject(i)
            require(row.getString("day") == days[i] && time.matches(row.getString("wake")))
            row.getBoolean("alarm")
            if (row.has("bedtime")) require(time.matches(row.getString("bedtime")))
        }
        if (record.has("alarm") && !record.isNull("alarm")) {
            val alarm = record.getJSONObject("alarm")
            require(Regex("local-[0-9]{1,16}").matches(alarm.getString("alarm_id")))
            require(alarm.getString("state") in listOf("countdown", "ringing", "snoozed", "up", "scrubbed"))
            require(Instant.parse(alarm.getString("deadline")) >= Instant.parse(alarm.getString("launch_at")))
        }
        return record
    }
    @Synchronized fun save(ctx: Context, record: JSONObject) {
        validate(record)
        // The WebView cannot consume an occurrence or overwrite a native transition.
        val prior = runCatching { load(ctx) }.getOrNull()
        record.put("lastFired", prefs(ctx).getString("consumedId", ""))
        val incoming = record.optJSONObject("alarm")
        val previous = prior?.optJSONObject("alarm")
        if (incoming?.optString("state") == "ringing" ||
            (previous != null && incoming?.optString("state") == "countdown" && previous.optString("alarm_id") == incoming.optString("alarm_id") && previous.optString("state") != "countdown")) {
            record.put("alarm", previous ?: JSONObject.NULL)
        }
        check(prefs(ctx).edit().putString("schedule", record.toString()).putBoolean("active", true).commit())
        if (record.optJSONObject("alarm")?.optString("state") in listOf("snoozed", "up", "scrubbed"))
            dismiss(ctx)
        arm(ctx)
    }
    private fun dismiss(ctx: Context) {
        AlarmPresentation.dismiss(ctx)
    }
    fun armedAt(ctx: Context) = prefs(ctx).getLong("armedAt", 0)
    @Synchronized fun clockChanged(ctx: Context) {
        // A countdown is a wall-clock projection, not an elapsed-time snooze.
        val record = runCatching { load(ctx) }.getOrNull()
        if (record?.optJSONObject("alarm")?.optString("state") == "countdown") {
            record.remove("alarm")
            check(prefs(ctx).edit().putString("schedule", record.toString()).commit())
        }
        prefs(ctx).edit().remove("armedAt").remove("armedId").commit()
        arm(ctx); WallActivity.current?.localChanged()
    }
    @Synchronized fun mode(ctx: Context, on: Boolean) {
        check(prefs(ctx).edit().putBoolean("active", on).commit()); if (!on) dismiss(ctx); arm(ctx)
    }
    private fun pending(ctx: Context) = PendingIntent.getBroadcast(ctx, 14,
        Intent(ctx, ScheduleReceiver::class.java).setAction("app.flightday.LOCAL_ALARM"),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    @Synchronized fun arm(ctx: Context) {
        val manager = ctx.getSystemService(AlarmManager::class.java)
        manager.cancel(pending(ctx))
        val stored = prefs(ctx)
        val priorAt = stored.getLong("armedAt", 0)
        val priorId = stored.getString("armedId", null)
        check(stored.edit().remove("armedAt").remove("armedId").commit())
        if (!active(ctx)) return
        val record = runCatching { load(ctx) }.getOrNull() ?: return
        if (android.os.Build.VERSION.SDK_INT >= 31 && !manager.canScheduleExactAlarms()) return
        val rows = record.getJSONArray("days")
        val weekly = (0..6).map { rows.getJSONObject(it).let { day -> LocalAlarmDay(day.getString("wake"), day.getBoolean("alarm")) } }
        val snooze = record.optJSONObject("alarm")?.takeIf { it.optString("state") == "snoozed" }?.let {
            LocalAlarmPlan(Instant.parse(it.getString("launch_at")).toEpochMilli(), it.getString("alarm_id"))
        }
        val now = System.currentTimeMillis()
        val alarmState = record.optJSONObject("alarm")?.optString("state")
        val overdue = priorId?.takeIf { record.getBoolean("enabled") && LocalAlarmPlanner.due(priorAt, now) && alarmState in listOf("countdown", "snoozed") }?.let { LocalAlarmPlan(priorAt, it) }
        val plan = overdue ?: LocalAlarmPlanner.next(weekly, record.getBoolean("enabled"), now, snooze) ?: return
        // A late/stale broadcast cannot ring the newly scheduled alarm.
        check(stored.edit().putLong("armedAt", plan.at).putString("armedId", plan.id).commit())
        val show = PendingIntent.getActivity(ctx, 14, Intent(ctx, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        manager.setAlarmClock(AlarmManager.AlarmClockInfo(plan.at, show), pending(ctx))
    }
    @Synchronized fun fire(ctx: Context) {
        if (!active(ctx)) return
        val stored = prefs(ctx)
        val at = stored.getLong("armedAt", 0)
        val id = stored.getString("armedId", null) ?: return
        if (!LocalAlarmPlanner.due(at, System.currentTimeMillis())) return
        val record = load(ctx) ?: return
        if (!record.getBoolean("enabled")) return
        val old = record.optJSONObject("alarm")
        if (!AlarmDeliveryPolicy.shouldRing(id, at, stored.getString("consumedId", "") ?: "", old?.optString("state"), old?.optString("launch_at"))) { arm(ctx); return }
        val alarm = if (old?.optString("alarm_id") == id) JSONObject(old.toString()) else JSONObject()
            .put("alarm_id", id).put("deadline", Instant.ofEpochMilli(at + 1800000).toString())
            .put("screens", JSONArray().put("scr_local")).put("audio_screens", JSONArray().put("scr_local"))
            .put("crew", "everyone").put("quiet", false).put("test", false)
        alarm.put("state", "ringing").put("launch_at", Instant.ofEpochMilli(at).toString())
        record.put("lastFired", id).put("sleeping", false).put("alarm", alarm)
        check(stored.edit().putString("consumedId", id).putString("schedule", record.toString()).commit())
        NightAudioService.command(ctx, "play", JSONObject().put("url", "asset:///web/audio/morning.m4a")
            .put("gain", 1).put("fadeMs", 1000).put("alarm", true))
        WallActivity.current?.localChanged(); arm(ctx)
    }
    fun ringing(ctx: Context) = runCatching { load(ctx)?.optJSONObject("alarm")?.optString("state") == "ringing" }.getOrDefault(false)
    @Synchronized fun snooze(ctx: Context) {
        val record = load(ctx) ?: return
        val alarm = record.optJSONObject("alarm") ?: return
        if (alarm.optString("state") != "ringing") return
        val at = AlarmDeliveryPolicy.snoozeAt(System.currentTimeMillis())
        alarm.put("state", "snoozed").put("launch_at", Instant.ofEpochMilli(at).toString()).put("count_at", Instant.ofEpochMilli(at).toString())
            .put("deadline", Instant.ofEpochMilli(at + 1800000).toString())
        check(prefs(ctx).edit().putString("schedule", record.toString()).commit())
        dismiss(ctx)
         WallActivity.current?.localChanged(); arm(ctx)
    }
    @Synchronized fun up(ctx: Context) {
        val record = runCatching { load(ctx) }.getOrNull()
        if (record != null) {
            record.optJSONObject("alarm")?.put("state", "up"); record.put("sleeping", false)
            check(prefs(ctx).edit().putString("schedule", record.toString()).commit())
        }
        dismiss(ctx)
         WallActivity.current?.localChanged(); arm(ctx)
    }
    @Synchronized fun stopAudio(ctx: Context) {
        NightAudioService.command(ctx, "stop", JSONObject().put("fadeMs", 300))
        if (active(ctx)) runCatching { load(ctx) }.getOrNull()?.let { record ->
            record.put("sound", "Off")
            check(prefs(ctx).edit().putString("schedule", record.toString()).commit())
        }
        NightAudioService.command(ctx, "stop", JSONObject().put("fadeMs", 300))
        WallActivity.current?.localChanged()
    }
}
