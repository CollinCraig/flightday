package app.flightday

import android.app.Activity
import android.content.Intent
import android.net.Uri

/** Official Android package, verified against its Google Play listing. Never installs anything. */
object AccuWeather {
    const val PACKAGE = "com.accuweather.android"
    const val HOME = "https://www.accuweather.com/"

    fun destination(url: String): Uri? = runCatching {
        Uri.parse(url).takeIf {
            it.scheme == "https" && it.host == "www.accuweather.com" && it.userInfo == null &&
                it.port == -1 && it.fragment == null && it.path in listOf("/", "/en/search-locations")
        }
    }.getOrNull()

    @Suppress("DEPRECATION")
    fun open(activity: Activity, url: String) {
        val uri = destination(url) ?: return
        val pm = activity.packageManager
        // PackageManager visibility is declared explicitly; both panel and Sony follow the same rule.
        val installed = runCatching { pm.getPackageInfo(PACKAGE, 0); true }.getOrDefault(false)
        if (installed) {
            val launched = runCatching {
                val launcher = (if (WallWeb.isTv(activity)) pm.getLeanbackLaunchIntentForPackage(PACKAGE) else null)
                    ?: pm.getLaunchIntentForPackage(PACKAGE)
                    ?: Intent(Intent.ACTION_VIEW, uri).setPackage(PACKAGE)
                activity.startActivity(launcher)
                true
            }.getOrDefault(false)
            if (launched) return
        }
        activity.startActivity(Intent(activity, WeatherActivity::class.java).putExtra("url", uri.toString()))
    }
}
