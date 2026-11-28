package app.flightday
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant
import java.time.ZoneId
class Fix2Test {
 private val days=(0..6).map { LocalAlarmDay("07:00",true) }
 private val now=Instant.parse("2026-11-17T10:00:00Z").toEpochMilli()
 @Test fun countdownDoesNotConsume(){assertTrue(AlarmDeliveryPolicy.shouldRing("local-1",1,"","countdown",null))}
 @Test fun coldProcessWithoutWebViewRings(){assertTrue(AlarmDeliveryPolicy.shouldRing("local-1",1,"",null,null))}
 @Test fun ringConsumes(){assertFalse(AlarmDeliveryPolicy.shouldRing("local-1",1,"local-1","ringing",null))}
 @Test fun rebootRecomputesWeeklyWithoutWebView(){assertEquals(now+7200000,LocalAlarmPlanner.next(days,true,now,null,ZoneId.of("America/New_York"))!!.at)}
 @Test fun zoneChangeMovesWallClockOneHour(){val a=LocalAlarmPlanner.next(days,true,now,null,ZoneId.of("America/New_York"))!!;val b=LocalAlarmPlanner.next(days,true,now,null,ZoneId.of("America/Chicago"))!!;assertEquals(3600000L,b.at-a.at)}
 @Test fun snoozeNeverDueEarly(){val at=AlarmDeliveryPolicy.snoozeAt(now);assertEquals(300000L,at-now);assertFalse(LocalAlarmPlanner.due(at,at-59000));assertFalse(LocalAlarmPlanner.due(at,at-1));assertTrue(LocalAlarmPlanner.due(at,at))}
 @Test fun webSnoozeIsoMillisecondsMatchNativeInstant(){val at=Instant.parse("2026-11-17T12:05:00.000Z").toEpochMilli();assertTrue(AlarmDeliveryPolicy.shouldRing("local-1",at,"local-1","snoozed","2026-11-17T12:05:00.000Z"));assertFalse(AlarmDeliveryPolicy.shouldRing("local-1",at,"local-1","snoozed","bad"))}
 @Test fun presentationWakesAtFireWithLockedScreenFlags(){assertTrue(AlarmDeliveryPolicy.showWhenLocked);assertTrue(AlarmDeliveryPolicy.turnScreenOn);assertEquals(10000L,AlarmDeliveryPolicy.wakeTimeout)}
 @Test fun deniedAndAbsentArmedStateAreHonest(){assertFalse(AlarmDeliveryPolicy.armed(false,now));assertFalse(AlarmDeliveryPolicy.armed(true,0));assertTrue(AlarmDeliveryPolicy.armed(true,now))}
}
