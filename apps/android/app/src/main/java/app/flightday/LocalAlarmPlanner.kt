package app.flightday

import java.time.Instant
import java.time.LocalTime
import java.time.ZoneId

internal data class LocalAlarmDay(val wake: String, val alarm: Boolean)
internal data class LocalAlarmPlan(val at: Long, val id: String)

/** Public wall-clock recurrence, including background snooze. No Android or HA side effects. */
internal object LocalAlarmPlanner {
    fun next(days: List<LocalAlarmDay>, enabled: Boolean, now: Long,
             snooze: LocalAlarmPlan? = null, zone: ZoneId = ZoneId.systemDefault()): LocalAlarmPlan? {
        require(days.size == 7)
        val times = days.map { LocalTime.parse(it.wake) }
        if (!enabled) return null
        val today = Instant.ofEpochMilli(now).atZone(zone).toLocalDate()
        val weekly = (0..7).firstNotNullOfOrNull { offset ->
            val date = today.plusDays(offset.toLong())
            val index = date.dayOfWeek.value - 1
            val at = date.atTime(times[index]).atZone(zone).toInstant().toEpochMilli()
            if (days[index].alarm && at > now) LocalAlarmPlan(at, "local-$at") else null
        }
        return listOfNotNull(weekly, snooze?.takeIf { it.at > now }).minByOrNull { it.at }
    }
    fun due(at: Long, now: Long) = at > 0 && now >= at && now - at <= 120000
}
