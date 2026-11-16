package app.flightday

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.util.concurrent.ConcurrentHashMap

/**
 * The launcher half of TV mode: every app that shows up on an Android TV home
 * screen (MAIN + LEANBACK_LAUNCHER), with its banner, and a way to start it.
 */
object TvApps {
    private val banners = ConcurrentHashMap<String, ByteArray>()

    private fun leanbackActivities(ctx: Context): List<ActivityInfo> =
        ctx.packageManager.queryIntentActivities(
            Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LEANBACK_LAUNCHER), 0
        ).map { it.activityInfo }.filter { it.packageName != ctx.packageName }

    fun list(ctx: Context): JSONArray {
        val pm = ctx.packageManager
        val out = JSONArray()
        val seen = HashSet<String>()
        runCatching {
            leanbackActivities(ctx).forEach { ai ->
                if (!seen.add(ai.packageName)) return@forEach      // one tile per app
                out.put(
                    JSONObject().put("pkg", ai.packageName).put("cls", ai.name)
                        .put("label", ai.loadLabel(pm).toString())
                        .put("banner", ai.bannerResource != 0 || ai.applicationInfo.banner != 0)
                )
            }
        }.onFailure { Log.w(WallWeb.TAG, "app list failed", it) }
        return out
    }

    /** PNG of the app's TV banner (320x180), or its icon when it ships no banner. */
    fun banner(ctx: Context, pkg: String): ByteArray? {
        banners[pkg]?.let { return it }
        return runCatching {
            val pm = ctx.packageManager
            val ai = leanbackActivities(ctx).firstOrNull { it.packageName == pkg } ?: return null
            val banner: Drawable? = ai.loadBanner(pm) ?: ai.applicationInfo.loadBanner(pm)
            val d = banner ?: ai.loadIcon(pm)
            val (w, h) = if (banner != null) 480 to 270 else 192 to 192
            val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            d.setBounds(0, 0, w, h)
            d.draw(Canvas(bmp))
            val bytes = ByteArrayOutputStream().also { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
            bmp.recycle()
            banners[pkg] = bytes
            bytes
        }.getOrNull()
    }

    fun launch(ctx: Context, pkg: String, cls: String?): Boolean = runCatching {
        val pm = ctx.packageManager
        val intent = (if (!cls.isNullOrBlank()) Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LEANBACK_LAUNCHER).setComponent(ComponentName(pkg, cls)) else null)
            ?: pm.getLeanbackLaunchIntentForPackage(pkg) ?: pm.getLaunchIntentForPackage(pkg) ?: return false
        ctx.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED))
        true
    }.getOrElse { Log.w(WallWeb.TAG, "launch $pkg failed", it); false }

    /** True when this app is the device's default HOME. */
    fun isDefaultHome(ctx: Context): Boolean = runCatching {
        ctx.packageManager.resolveActivity(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME), PackageManager.MATCH_DEFAULT_ONLY)
            ?.activityInfo?.packageName == ctx.packageName
    }.getOrDefault(false)
}
