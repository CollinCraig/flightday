package app.flightday
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class AlarmDeliveryPolicyTest {
    @Test fun alarmFocusUsesAlarmStreamWithManualTransientFocus() {
        assertEquals(4, AlarmDeliveryPolicy.usage)
        assertEquals(4, AlarmDeliveryPolicy.contentType)
        assertEquals(2, AlarmDeliveryPolicy.focusGain)
        assertFalse(AlarmDeliveryPolicy.automaticFocus)
    }
    @Test fun permissionBoundaryMatrix() {
        for (sdk in 29..36) for (granted in listOf(false,true)) {
            assertEquals(sdk >= 33 && !granted, AlarmDeliveryPolicy.needsNotificationRequest(sdk,granted))
            assertEquals(sdk < 34 || granted, AlarmDeliveryPolicy.fullScreenAllowed(sdk,granted))
        }
    }
    @Test fun weeklyScheduleRingsOnceAndSnoozeOnce() {
        val now = Instant.parse("2026-11-16T11:59:00Z").toEpochMilli()
        val plan = LocalAlarmPlanner.next((0..6).map { LocalAlarmDay("07:00",true) },true,now,null,ZoneId.of("America/New_York"))!!
        assertTrue(LocalAlarmPlanner.due(plan.at,plan.at))
        assertTrue(AlarmDeliveryPolicy.shouldRing(plan.id,plan.at,"",null,null))
        for(state in listOf("ringing","up","scrubbed")) assertFalse(AlarmDeliveryPolicy.shouldRing(plan.id,plan.at,plan.id,state,Instant.ofEpochMilli(plan.at).toString()))
        val snoozed = plan.at+300000
        assertTrue(AlarmDeliveryPolicy.shouldRing(plan.id,snoozed,plan.id,"snoozed",Instant.ofEpochMilli(snoozed).toString()))
        assertFalse(AlarmDeliveryPolicy.shouldRing(plan.id,plan.at,plan.id,"snoozed",Instant.ofEpochMilli(snoozed).toString()))
        assertFalse(AlarmDeliveryPolicy.shouldRing(plan.id,snoozed,plan.id,"ringing",Instant.ofEpochMilli(snoozed).toString()))
    }
}
