package app.flightday
import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
class Fix3Test {
 @Test fun queuedAndLateBridgeMessagesAfterCloseAreIgnored() {
  val worker=BridgeWorker(); val started=CountDownLatch(1); val release=CountDownLatch(1); val ran=CountDownLatch(1)
  worker.execute { started.countDown(); release.await(2,TimeUnit.SECONDS) }
  assertTrue(started.await(2,TimeUnit.SECONDS))
  worker.execute { ran.countDown() }; worker.close(); worker.execute { fail("late callback ran") }
  release.countDown(); assertFalse(ran.await(100,TimeUnit.MILLISECONDS)); worker.close()
 }
 @Test fun webUpThenNextSecureOccurrenceIsEligible() = nextAfterUp()
 @Test fun nativeUpThenNextSecureOccurrenceIsEligible() = nextAfterUp()
 private fun nextAfterUp() {
  assertFalse(AlarmDeliveryPolicy.shouldRing("local-1",1,"local-1","up",null))
  assertTrue(AlarmDeliveryPolicy.shouldRing("local-2",2,"local-1","up",null))
  assertTrue(AlarmDeliveryPolicy.fullScreenAllowed(34,true))
 }
 @Test fun twoConsecutiveOccurrencesConsumeIndependently() {
  var consumed=""
  for(i in 1..2){val id="local-$i";assertTrue(AlarmDeliveryPolicy.shouldRing(id,i.toLong(),consumed,"up",null));consumed=id;assertFalse(AlarmDeliveryPolicy.shouldRing(id,i.toLong(),consumed,"ringing",null))}
 }
}
