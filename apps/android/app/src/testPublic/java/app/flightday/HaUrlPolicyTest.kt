package app.flightday
import org.junit.Test
import org.junit.Assert.*
class HaUrlPolicyTest {
 @Test fun accept_rfc1918_10() { assertNotNull(HaUrlPolicy.validate("http://10.1.2.3:8123")) }
 @Test fun accept_rfc1918_172() { assertNotNull(HaUrlPolicy.validate("http://172.16.0.10")) }
 @Test fun accept_rfc1918_192() { assertNotNull(HaUrlPolicy.validate("http://192.168.0.10")) }
 @Test fun accept_link_local_v4() { assertNotNull(HaUrlPolicy.validate("http://169.254.1.2")) }
 @Test fun accept_ula() { assertNotNull(HaUrlPolicy.validate("http://[fd12::1]:8123")) }
 @Test fun accept_ula_fc() { assertNotNull(HaUrlPolicy.validate("http://[fc00::1]")) }
 @Test fun accept_link_local_v6() { assertNotNull(HaUrlPolicy.validate("http://[fe80::1]")) }
 @Test fun accept_local_name() { assertNotNull(HaUrlPolicy.validate("http://ha.local:8123")) }
 @Test fun accept_tailscale_cgnat() { assertNotNull(HaUrlPolicy.validate("http://100.64.0.10")) }
 @Test fun accept_tailscale_name() { assertNotNull(HaUrlPolicy.validate("http://ha.example.ts.net:8123")) }
 @Test fun accept_https_public() { assertNotNull(HaUrlPolicy.validate("https://example.com:443")) }
 @Test fun accept_https_public_ip() { assertNotNull(HaUrlPolicy.validate("https://8.8.8.8")) }
 @Test fun accept_https_public_v6() { assertNotNull(HaUrlPolicy.validate("https://[2001:4860:4860::8888]")) }
 @Test fun refuse_public_v4() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://8.8.8.8") } }
 @Test fun refuse_public_v6() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://[2001:4860:4860::8888]") } }
 @Test fun refuse_public_dns() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://example.com") } }
 @Test fun refuse_lan() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://ha.lan") } }
 @Test fun refuse_home() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://ha.home") } }
 @Test fun refuse_decimal() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://3232235530") } }
 @Test fun refuse_hex() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://0xc0a8000a") } }
 @Test fun refuse_octal() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://0300.0250.0.012") } }
 @Test fun refuse_mapped_v6() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://[::ffff:8.8.8.8]") } }
 @Test fun refuse_mapped_hex() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://[::ffff:808:808]") } }
 @Test fun refuse_userinfo() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://ha.local@8.8.8.8") } }
 @Test fun refuse_private_userinfo() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://user@ha.local") } }
 @Test fun refuse_trailing_dot() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://ha.local.") } }
 @Test fun refuse_mixed_case() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://HA.local") } }
 @Test fun refuse_idn() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://hà.local") } }
 @Test fun refuse_punycode() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://xn--h-0fa.local") } }
 @Test fun refuse_port_overflow() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://ha.local:65536") } }
 @Test fun refuse_port_zero() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://ha.local:0") } }
 @Test fun refuse_port_leading_zero() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://ha.local:08123") } }
 @Test fun refuse_private_dns_resolution() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://internal.example.test") } }
 @Test fun refuse_loopback() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://127.0.0.1") } }
 @Test fun refuse_localhost() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://localhost") } }
 @Test fun refuse_cgnat_lower() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://100.63.255.255") } }
 @Test fun refuse_cgnat_upper() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://100.128.0.1") } }
 @Test fun refuse_rfc172_lower() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://172.15.0.1") } }
 @Test fun refuse_rfc172_upper() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://172.32.0.1") } }
 @Test fun refuse_ula_public() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://[fb00::1]") } }
 @Test fun refuse_fe80_upper() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://[fec0::1]") } }
 @Test fun refuse_short_ipv4() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://10.1") } }
 @Test fun refuse_encoded() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("http://%31%30.0.0.1") } }
 @Test fun refuse_bad_scheme() { assertThrows(Exception::class.java) { HaUrlPolicy.validate("file:///tmp/a") } }
 @Test fun redirectToPublicRefused() { HaUrlPolicy.configured="http://192.168.0.10";assertFalse(HaUrlPolicy.permits("http://8.8.8.8")) }
 @Test fun otherPrivateOriginRefused() { HaUrlPolicy.configured="http://192.168.0.10";assertFalse(HaUrlPolicy.permits("http://10.0.0.1")) }
 @Test fun selectedOriginAccepted() { HaUrlPolicy.configured="http://192.168.0.10";assertTrue(HaUrlPolicy.permits("http://192.168.0.10/api")) }
}
