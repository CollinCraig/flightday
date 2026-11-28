package app.flightday
import org.junit.Assert.*
import org.junit.Test
class PublicEntryTest {
 @Test fun onlyHomeLinksAreAccepted() {
  assertTrue(PublicEntry.allowed("flightday://wall"))
  assertTrue(PublicEntry.allowed("flightday://wall/"))
  listOf(null,"omarchywall://wall","flightday://other","flightday://wall?demo=1","flightday://wall/#code","flightday://wall/path","flightday://user@wall","flightday://wall:80","https://wall","invalid %").forEach { assertFalse(PublicEntry.allowed(it)) }
 }
}
