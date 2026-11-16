package app.flightday

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import org.json.JSONObject

@Suppress("DEPRECATION")
class HaDiscovery(context: Context, private val found: (JSONObject) -> Unit) {
    private val nsd = context.getSystemService(NsdManager::class.java)
    private val queue = java.util.ArrayDeque<NsdServiceInfo>()
    private var resolving = false
    @Volatile private var active = false
    private val listener = object : NsdManager.DiscoveryListener {
        override fun onDiscoveryStarted(type: String) {}
        override fun onDiscoveryStopped(type: String) {}
        override fun onStartDiscoveryFailed(type: String, code: Int) { active = false }
        override fun onStopDiscoveryFailed(type: String, code: Int) {}
        override fun onServiceLost(service: NsdServiceInfo) {}
        override fun onServiceFound(service: NsdServiceInfo) { synchronized(queue) { if(active) { queue.add(service); resolveNext() } } }
    }
    private fun resolveNext() {
        if (!active || resolving || queue.isEmpty()) return
        resolving = true
        nsd.resolveService(queue.remove(), object : NsdManager.ResolveListener {
            override fun onResolveFailed(info: NsdServiceInfo, code: Int) { next() }
            override fun onServiceResolved(info: NsdServiceInfo) {
                if (active) {
                    val host = info.host?.hostAddress
                    if (host != null) {
                        fun txt(key: String) = info.attributes[key]?.toString(Charsets.UTF_8)
                        val address = if (host.contains(':')) "[$host]" else host
                        found(JSONObject().put("url", "http://$address:${info.port}").put("name", txt("location_name") ?: info.serviceName).put("version", txt("version") ?: JSONObject.NULL))
                    }
                }
                next()
            }
            private fun next() { synchronized(queue) { resolving = false; resolveNext() } }
        })
    }
    fun start() { if (!active) { active = true; nsd.discoverServices("_home-assistant._tcp.", NsdManager.PROTOCOL_DNS_SD, listener) } }
    fun stop() { if(active) runCatching { nsd.stopServiceDiscovery(listener) }; active=false; synchronized(queue) { queue.clear() } }
}
