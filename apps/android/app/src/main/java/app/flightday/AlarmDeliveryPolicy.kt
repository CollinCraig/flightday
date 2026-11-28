package app.flightday

/** Platform-independent decisions shared by delivery and setup. */
internal object AlarmDeliveryPolicy {
    const val notificationId = 21
    const val channel = "flightday_alarm_v1"
    const val usage = 4 // AudioAttributes.USAGE_ALARM
    const val contentType = 4 // CONTENT_TYPE_SONIFICATION
    const val focusGain = 2 // AUDIOFOCUS_GAIN_TRANSIENT
    const val automaticFocus = false
    fun shouldRing(id: String, at: Long, fired: String, state: String?, launch: String?): Boolean {
        if (at <= 0) return false
        return id != fired || (state == "snoozed" && runCatching { java.time.Instant.parse(launch).toEpochMilli() == at }.getOrDefault(false))
    }
    const val showWhenLocked = true
    const val turnScreenOn = true
    const val wakeTimeout = 10_000L
    fun snoozeAt(now: Long) = now + 300_000L
    fun armed(exact: Boolean, at: Long) = exact && at > 0
    fun needsNotificationRequest(sdk: Int, granted: Boolean) = sdk >= 33 && !granted
    fun fullScreenAllowed(sdk: Int, allowed: Boolean) = sdk < 34 || allowed
}
