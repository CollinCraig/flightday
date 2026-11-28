package app.flightday

import org.junit.Assert.*
import org.junit.Test

class Fix4Test {
    @Test fun sixSecureRingsAlwaysLeaveLaunchToSystemUi() {
        val keys = (1..6).map { AlarmSurfacePolicy.occurrenceKey("local-$it", "2026-11-${17 + it}T07:00:00Z") }
        assertEquals(6, keys.toSet().size)
        for (ignored in keys) for (visible in listOf(false, true)) for (interactive in listOf(false, true))
            assertFalse(AlarmSurfacePolicy.directLaunch(visible, true, interactive))
        assertFalse(AlarmSurfacePolicy.directLaunch(false, false, true))
        assertTrue(AlarmSurfacePolicy.directLaunch(true, false, true))
    }
    @Test fun snoozeHasNewIntentIdentityButDuplicatePlaybackDoesNot() {
        val original = AlarmSurfacePolicy.occurrenceKey("local-1", "2026-11-17T07:00:00Z")
        assertEquals(original, AlarmSurfacePolicy.occurrenceKey("local-1", "2026-11-17T07:00:00Z"))
        assertNotEquals(original, AlarmSurfacePolicy.occurrenceKey("local-1", "2026-11-17T07:05:00Z"))
    }
    @Test fun notificationUpCleansCreatedAndUncreatedActivityTasks() {
        for (created in listOf(false, true)) {
            var audio = true; var activity = created; var pendingTask = true; var notification = true
            AlarmSurfacePolicy.dismiss({ audio = false }, { activity = false }, { pendingTask = false }, { notification = false })
            assertFalse(audio); assertFalse(activity); assertFalse(pendingTask); assertFalse(notification)
        }
    }
    @Test fun taskCleanupAndNotificationCancelSurviveAnEarlierDismissalFailure() {
        for (failure in 0..2) {
            val calls = mutableListOf<Int>()
            fun step(n: Int) { calls += n; if (n == failure) throw IllegalStateException("dismissal") }
            try { AlarmSurfacePolicy.dismiss({step(0)}, {step(1)}, {step(2)}, {step(3)}); fail() }
            catch (_: IllegalStateException) { assertEquals(listOf(0, 1, 2, 3), calls) }
        }
    }
}
