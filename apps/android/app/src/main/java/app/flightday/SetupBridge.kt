package app.flightday

import android.app.AlarmManager
import android.app.role.RoleManager
import android.content.Intent
import android.net.Uri
import android.os.PowerManager
import android.provider.Settings
import android.webkit.WebView
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import org.json.JSONObject
import java.util.concurrent.Executors

/** Origin-bound, main-frame-only RPC. Never attach credential methods through addJavascriptInterface. */
class SetupBridge(private val activity: WallActivity, private val web: WebView) {
    private val worker = Executors.newSingleThreadExecutor()
    private val vault = CredentialVault(activity)
    private val discoveries = mutableMapOf<String, HaDiscovery>()
    fun attach() {
        check(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) { "Update Android System WebView" }
        WebViewCompat.addWebMessageListener(web, "FlightDaySetup", setOf("https://${WallWeb.HOST}")) { _, message, origin, mainFrame, reply ->
            if (!mainFrame || origin.scheme != "https" || origin.host != WallWeb.HOST) return@addWebMessageListener
            val request = runCatching { JSONObject(message.data ?: "") }.getOrNull() ?: return@addWebMessageListener
            val id = request.optString("id")
            if (!Regex("[A-Za-z0-9_-]{1,64}").matches(id)) return@addWebMessageListener
            fun answer(data: Any?, error: String? = null) { activity.runOnUiThread {
                reply.postMessage(JSONObject().put("id", id).put("data", data ?: JSONObject.NULL).put("error", error ?: JSONObject.NULL).toString())
            } }
            val args = request.optJSONObject("args") ?: JSONObject()
            when (request.optString("method")) {
                "storeCredential" -> worker.execute { try { vault.save(args); answer(true) } catch (_: Exception) { answer(null, "credential_storage_failed") } }
                "loadCredential" -> worker.execute { try { answer(vault.load()) } catch (_: Exception) { answer(null, "credential_storage_failed") } }
                "discover" -> {
                    val discovery = HaDiscovery(activity) { house -> activity.runOnUiThread {
                        reply.postMessage(JSONObject().put("id", id).put("event", "discovery").put("data", house).toString())
                    } }
                    discoveries.remove(id)?.stop(); discoveries[id] = discovery
                    runCatching { discovery.start(); answer(true) }.onFailure { answer(null, "discovery_unavailable") }
                }
                "stopDiscovery" -> { discoveries.remove(args.optString("id"))?.stop(); answer(true) }
                "saveLocalSchedule" -> worker.execute { try { LocalSchedule.save(activity,args);answer(true) } catch (_:Exception) { answer(null,"local_schedule_invalid") } }
                "loadLocalSchedule" -> worker.execute { try { answer(LocalSchedule.load(activity)) } catch (_:Exception) { answer(null,"local_schedule_invalid") } }
                "localMode" -> worker.execute { try {LocalSchedule.mode(activity,args.optBoolean("enabled"));answer(true)} catch (_:Exception) {answer(null,"local_schedule_invalid")} }
                "requestCalendar" -> activity.requestCalendar { granted -> answer(granted,if(granted)null else "calendar_permission_denied") }
                "calendar" -> worker.execute { try { val from=args.getLong("from");val to=args.getLong("to");require(to>from&&to-from<=32L*86400000);answer(org.json.JSONTokener(CalendarSource.read(activity,from,to)).nextValue()) } catch (_:Exception) { answer(null,"calendar_unavailable") } }
                "permissions" -> answer(JSONObject().put("home", activity.getSystemService(RoleManager::class.java).isRoleHeld(RoleManager.ROLE_HOME))
                    .put("exactAlarm", (android.os.Build.VERSION.SDK_INT < 31 || activity.getSystemService(AlarmManager::class.java).canScheduleExactAlarms()))
                    .put("battery", activity.getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(activity.packageName)))
                "requestHome" -> { val roles=activity.getSystemService(RoleManager::class.java); if(roles.isRoleAvailable(RoleManager.ROLE_HOME)&&!roles.isRoleHeld(RoleManager.ROLE_HOME)) activity.startActivityForResult(roles.createRequestRoleIntent(RoleManager.ROLE_HOME),41); answer(true) }
                "requestExactAlarm" -> { if(!(android.os.Build.VERSION.SDK_INT < 31 || activity.getSystemService(AlarmManager::class.java).canScheduleExactAlarms())) activity.startActivity(Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:${activity.packageName}"))); answer(true) }
                "requestBattery" -> { activity.startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,Uri.parse("package:${activity.packageName}")));answer(true) }
                else -> answer(null,"unavailable")
            }
        }
    }
    fun close() { discoveries.values.forEach { it.stop() }; discoveries.clear(); worker.shutdown(); WebViewCompat.removeWebMessageListener(web,"FlightDaySetup") }
}
