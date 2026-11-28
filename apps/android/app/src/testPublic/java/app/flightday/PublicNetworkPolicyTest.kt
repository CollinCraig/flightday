package app.flightday

import java.net.URL
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class PublicNetworkPolicyTest {
    private val routes = listOf("/net/json", "/net/img", "/net/pass")
    private val publicHosts = listOf(
        "nasa.gov", "thespacedevs.com", "digitaloceanspaces.com",
        "wheretheiss.at", "spaceflightnewsapi.net", "open-meteo.com", "weather.gov",
    )
    private var previousConfiguration: String? = null

    @Before fun configureHome() {
        previousConfiguration = HaUrlPolicy.configured
        HaUrlPolicy.configured = "https://ha.example.test:8443/setup"
    }

    @After fun restoreHome() {
        HaUrlPolicy.configured = previousConfiguration
    }

    @Test fun jsonRefusesUnlistedHttps() = rejects("/net/json", "https://other.example.test/feed")

    @Test fun imageRefusesUnlistedHttps() = rejects("/net/img", "https://other.example.test/frame")

    @Test fun passRefusesUnlistedHttps() = rejects("/net/pass", "https://other.example.test/frame")

    @Test fun everyRouteAllowsConfiguredHttp() {
        HaUrlPolicy.configured = "http://ha.local:8123/setup"
        routes.forEach { allows(it, "http://ha.local:8123/resource?view=1") }
    }

    @Test fun everyRouteAllowsConfiguredHttps() {
        routes.forEach { allows(it, "https://ha.example.test:8443/resource?view=1") }
    }

    @Test fun everyRouteAllowsPublicServicesAndTheirSubdomainsOverHttps() {
        for (route in routes) {
            for (host in publicHosts) {
                allows(route, "https://$host/resource")
                allows(route, "https://api.$host/resource")
                rejects(route, "http://$host/resource")
            }
        }
    }

    @Test fun everyRouteChecksHomeSchemeHostAndEffectivePort() {
        HaUrlPolicy.configured = "https://ha.local/setup"
        for (route in routes) {
            allows(route, "https://ha.local:443/resource")
            rejects(route, "https://ha.local:8443/resource")
            rejects(route, "http://ha.local:443/resource")
            rejects(route, "https://other.local/resource")
        }
    }

    @Test fun everyRouteRefusesHomeAfterConfigurationIsCleared() {
        HaUrlPolicy.configured = null
        routes.forEach { rejects(it, "https://ha.example.test:8443/resource") }
    }

    @Test fun nightAudioRefusesUnlistedHttps() {
        assertFalse(NightAudioService.valid("https://other.example.test/audio.m4a"))
    }

    @Test fun nightAudioAllowsConfiguredHomeAndPublicServices() {
        assertTrue(NightAudioService.valid("https://HA.EXAMPLE.TEST:8443/audio.m4a"))
        HaUrlPolicy.configured = "http://ha.local:8123/setup"
        assertTrue(NightAudioService.valid("http://ha.local:8123/audio.m4a"))
        assertTrue(NightAudioService.valid("asset:///web/audio/morning.m4a"))
        publicHosts.forEach { assertTrue(NightAudioService.valid("https://api.$it/audio.m4a")) }
    }

    private fun allows(route: String, target: String) {
        assertNull("$route should accept $target", NetProxy.targetRejection(route, URL(target)))
    }

    private fun rejects(route: String, target: String) {
        assertEquals("$route should refuse $target", 403, NetProxy.targetRejection(route, URL(target)))
    }
}
