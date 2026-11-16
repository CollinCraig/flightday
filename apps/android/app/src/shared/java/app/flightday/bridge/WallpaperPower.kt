package app.flightday.bridge

import android.content.*
import android.os.BatteryManager
import android.os.PowerManager
import android.view.View
import android.webkit.WebView
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import org.json.JSONObject

/** Read-only, origin-bound power status for activity and dream WebViews, in both flavors. */
class WallpaperPower(private val web: WebView) : View.OnAttachStateChangeListener {
    private val context = web.context
    private val power = context.getSystemService(PowerManager::class.java)
    private var watching = false
    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) { push() }
    }
    private val thermal = PowerManager.OnThermalStatusChangedListener { push() }
    private fun snapshot(): JSONObject {
        val battery = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val result = JSONObject().put("powerSaver", power.isPowerSaveMode).put("thermal", power.currentThermalStatus)
        if (battery != null) {
            val level = battery.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = battery.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
            if (level >= 0 && scale > 0) result.put("level", (level.toDouble()/scale).coerceIn(0.0,1.0))
            result.put("charging", battery.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0)
        }
        return result
    }
    private fun push() { web.post {
        if (watching) runCatching { web.evaluateJavascript("window.OW&&OW.native&&OW.native('wallpaper-power',"+snapshot()+")",null) }
    } }
    fun attach() {
        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            WebViewCompat.addWebMessageListener(web,"FlightDayPower",setOf("https://appassets.androidplatform.net")) { _, _, origin, main, reply ->
                if (main && origin.scheme == "https" && origin.host == "appassets.androidplatform.net")
                    runCatching { reply.postMessage(snapshot().toString()) }
            }
        }
        web.addOnAttachStateChangeListener(this)
    }
    override fun onViewAttachedToWindow(view: View) {
        if (watching) return
        watching = true
        context.registerReceiver(receiver,IntentFilter().apply { addAction(Intent.ACTION_BATTERY_CHANGED); addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED) })
        power.addThermalStatusListener(context.mainExecutor,thermal)
        push()
    }
    override fun onViewDetachedFromWindow(view: View) {
        if (!watching) return
        watching = false
        context.unregisterReceiver(receiver)
        power.removeThermalStatusListener(thermal)
    }
}
