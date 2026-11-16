package app.flightday

import org.junit.Assert.*
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class LocalAlarmPlannerTest {
    private val zone = ZoneId.of("America/New_York")
    private val days = (0..6).map { LocalAlarmDay(if (it < 5) "07:00" else "08:30", it < 5) }
    private fun epoch(value: String) = Instant.parse(value).toEpochMilli()
    private fun next(now: String, rows: List<LocalAlarmDay> = days, enabled: Boolean = true,
                     snooze: LocalAlarmPlan? = null) = LocalAlarmPlanner.next(rows, enabled, epoch(now), snooze, zone)

    @Test fun weekdayUsesLocalTime() {
        val at = epoch("2026-11-16T12:00:00Z")
        assertEquals(LocalAlarmPlan(at, "local-$at"), next("2026-11-16T11:59:00Z"))
    }
    @Test fun disabledWeekendWaitsForMonday() {
        assertEquals(epoch("2026-11-16T12:00:00Z"), next("2026-11-13T13:00:00Z")!!.at)
    }
    @Test fun disabledDayIsSkipped() {
        val rows = days.mapIndexed { i, row -> if (i == 1) row.copy(alarm = false) else row }
        assertEquals(epoch("2026-11-18T12:00:00Z"), next("2026-11-16T13:00:00Z", rows)!!.at)
    }
    @Test fun backgroundSnoozePreservesTheOriginalAlarmId() {
        val snooze = LocalAlarmPlan(epoch("2026-11-16T12:10:00Z"), "local-1794830400000")
        assertEquals(snooze, next("2026-11-16T12:00:01Z", snooze = snooze))
    }
    @Test fun expiredSnoozeDoesNotReplay() {
        assertEquals(epoch("2026-11-17T12:00:00Z"), next("2026-11-16T12:11:00Z",
            snooze = LocalAlarmPlan(epoch("2026-11-16T12:10:00Z"), "local-old"))!!.at)
    }
    @Test fun masterOffCancelsWeeklyAndSnoozedAlarms() {
        assertNull(next("2026-11-16T12:00:01Z", enabled = false,
            snooze = LocalAlarmPlan(epoch("2026-11-16T12:10:00Z"), "local-old")))
    }
    @Test fun springClockGapResolvesForward() {
        val rows = days.map { LocalAlarmDay("02:30", true) }
        assertEquals(epoch("2026-03-08T07:30:00Z"), next("2026-03-08T05:00:00Z", rows)!!.at)
    }
    @Test fun autumnClockRepeatRingsOnceAtTheFirstOccurrence() {
        val rows = days.map { LocalAlarmDay("01:30", true) }
        assertEquals(epoch("2026-11-01T05:30:00Z"), next("2026-11-01T04:00:00Z", rows)!!.at)
        assertEquals(epoch("2026-11-02T06:30:00Z"), next("2026-11-01T05:31:00Z", rows)!!.at)
    }
    @Test fun staleDeliveriesAreRejected() {
        val at = epoch("2026-11-16T12:00:00Z")
        assertTrue(LocalAlarmPlanner.due(at, at + 30000))
        assertFalse(LocalAlarmPlanner.due(at, at + 120001))
        assertFalse(LocalAlarmPlanner.due(at, at - 1))
        assertFalse(LocalAlarmPlanner.due(0, at))
    }
    @Test(expected = IllegalArgumentException::class) fun incompleteWeekIsRejected() {
        next("2026-11-16T12:00:00Z", emptyList())
    }
}
