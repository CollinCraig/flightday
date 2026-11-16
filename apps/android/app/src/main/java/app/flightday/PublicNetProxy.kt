package app.flightday

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.util.Log
import android.webkit.WebResourceResponse
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap

/**
 * Same-origin fetch + disk cache for the dashboard's public data feeds.
 *
 *   /net/json?u=<url>&ttl=<seconds>   cached JSON pass-through (stale copy served when offline / rate-limited)
 *   /net/img?u=<url>&w=<pixels>       cached image, downscaled to w pixels wide
 *
 * Why native: no CORS problems, images become same-origin (so the page can sample
 * luminance / pre-blur them on a canvas), huge originals are downscaled before the
 * WebView ever decodes them, and API rate limits are respected across restarts.
 */
class NetProxy(private val ctx: Context) {
    private val dir = File(ctx.cacheDir, "net").apply { mkdirs() }
    private val backoffUntil = ConcurrentHashMap<String, Long>()
    private val locks = ConcurrentHashMap<String, Any>()

    fun handle(uri: Uri): WebResourceResponse {
        return try {
            if (uri.path == "/net/local") return error(404, "Not Found")
            if (uri.path == "/net/appbanner") {
                val png = TvApps.banner(ctx, uri.getQueryParameter("pkg") ?: "") ?: return error(404, "Not Found")
                return WebResourceResponse("image/png", null, 200, "OK", mapOf("Cache-Control" to "max-age=86400"), ByteArrayInputStream(png))
            }
            val u = uri.getQueryParameter("u") ?: return error(400, "Bad Request")
            val target = URL(u)
            when (uri.path) {
                // live pictures from the LAN (Home Assistant camera frames, album art): no cache, images only.
                // The page is https, HA is plain http; this keeps them same-origin instead of mixed content.
                "/net/pass" -> {
                    if (!lanHost(target) && !publicHost(target)) return error(403, "Forbidden")
                    val c = open(target, "image/*")
                    c.readTimeout = 15000
                    if (c.responseCode != 200) return error(404, "Not Found")
                    val type = (c.contentType ?: "").substringBefore(';').trim()
                    if (!type.startsWith("image/")) { c.disconnect(); return error(415, "Unsupported Media Type") }
                    WebResourceResponse(type, null, 200, "OK", mapOf("Cache-Control" to "no-store"), c.inputStream)
                }
                "/net/json" -> {
                    if (!allowedJson(target)) return error(403, "Forbidden")
                    json(target, (uri.getQueryParameter("ttl")?.toLongOrNull() ?: 900L).coerceIn(5L, 7 * 86400L))
                }
                "/net/img" -> {
                    if (!allowedImage(target)) return error(403, "Forbidden")
                    image(target, (uri.getQueryParameter("w")?.toIntOrNull() ?: 1920).coerceIn(32, 3840))
                }
                else -> error(404, "Not Found")
            }
        } catch (t: Throwable) {
            Log.w(WallWeb.TAG, "proxy request failed")
            error(502, "Bad Gateway")
        }
    }

    // ---- policy -----------------------------------------------------------------

    private val publicHosts = listOf(
        "nasa.gov", "thespacedevs.com", "digitaloceanspaces.com",
        "wheretheiss.at", "spaceflightnewsapi.net", "open-meteo.com", "weather.gov",
    )

    private fun publicHost(u: URL) =
        u.protocol == "https" && publicHosts.any { u.host == it || u.host.endsWith(".$it") }

    /** LAN targets (Home Assistant, the usage.json share) may be plain http. */
    private fun lanHost(u: URL): Boolean {
        val h = u.host
        if (u.protocol != "http" && u.protocol != "https") return false
        return h == "localhost" || h.endsWith(".local") || h.endsWith(".lan") || h.startsWith("10.") ||
            h.startsWith("192.168.") || Regex("^172\\.(1[6-9]|2\\d|3[01])\\..*").matches(h) ||
            Regex("^100\\.(6[4-9]|[7-9]\\d|1[01]\\d|12[0-7])\\..*").matches(h) // tailscale CGNAT
    }

    private fun allowedJson(u: URL) = publicHost(u) || lanHost(u)
    private fun allowedImage(u: URL) = publicHost(u) || lanHost(u)   // wallhub serves its cached launch / background images

    // ---- json -------------------------------------------------------------------

    private fun json(u: URL, ttlSec: Long): WebResourceResponse {
        val f = File(dir, sha1(u.toString()) + ".json")
        val now = System.currentTimeMillis()
        synchronized(lock(f.name)) {
            val age = if (f.exists()) (now - f.lastModified()) / 1000 else Long.MAX_VALUE
            if (age <= ttlSec) return file(f, "application/json", "hit", age)
            val blockedUntil = backoffUntil[u.host] ?: 0L
            if (now >= blockedUntil) {
                try {
                    val c = open(u, "application/json")
                    val code = c.responseCode
                    if (code == 200) {
                        val tmp = File(dir, f.name + ".tmp")
                        c.inputStream.use { i -> FileOutputStream(tmp).use { o -> copyLimited(i, o, 6L shl 20) } }
                        tmp.renameTo(f)
                        f.setLastModified(now)
                        backoffUntil.remove(u.host)
                        return file(f, "application/json", "miss", 0)
                    }
                    // Let the weather client retry optional minutely probability without suppressing all forecasts.
                    if (code == 400 && u.host == "api.open-meteo.com") {
                        c.disconnect()
                        return error(400, "Bad Request")
                    }
                    val retry = c.getHeaderField("Retry-After")?.toLongOrNull()
                    val wait = when {
                        code == 429 -> (retry ?: 900L).coerceIn(60L, 3600L)
                        code >= 500 -> 300L
                        else -> 120L
                    }
                    backoffUntil[u.host] = now + wait * 1000
                    Log.w(WallWeb.TAG, "feed ${u.host} -> HTTP $code, backing off ${wait}s")
                } catch (t: Throwable) {
                    backoffUntil[u.host] = now + 60_000
                    Log.w(WallWeb.TAG, "feed ${u.host} unreachable: ${t.message}")
                }
            }
            // Offline / rate-limited: last known data is better than nothing.
            return if (f.exists()) file(f, "application/json", "stale", age) else error(503, "Service Unavailable")
        }
    }

    // ---- images -----------------------------------------------------------------

    private fun image(u: URL, w: Int): WebResourceResponse {
        val key = sha1("$u|$w")
        synchronized(lock(key)) {
            listOf("jpg" to "image/jpeg", "png" to "image/png").forEach { (ext, mime) ->
                val f = File(dir, "$key.$ext")
                if (f.exists() && f.length() > 0) {
                    f.setLastModified(System.currentTimeMillis())
                    return file(f, mime, "hit", 0, cacheable = true)
                }
            }
            val raw = File(dir, "$key.raw")
            try {
                val c = open(u, "image/*")
                if (c.responseCode != 200) return error(404, "Not Found")
                c.inputStream.use { i -> FileOutputStream(raw).use { o -> copyLimited(i, o, 60L shl 20) } }

                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(raw.path, bounds)
                if (bounds.outWidth <= 0) return error(415, "Unsupported Media Type")
                var sample = 1
                while (bounds.outWidth / (sample * 2) >= w) sample *= 2
                var bmp = BitmapFactory.decodeFile(raw.path, BitmapFactory.Options().apply { inSampleSize = sample })
                    ?: return error(415, "Unsupported Media Type")
                if (bmp.width > w) {
                    val h = Math.round(bmp.height * (w.toFloat() / bmp.width))
                    val scaled = Bitmap.createScaledBitmap(bmp, w, h.coerceAtLeast(1), true)
                    if (scaled !== bmp) bmp.recycle()
                    bmp = scaled
                }
                val png = bmp.hasAlpha() && bounds.outMimeType != "image/jpeg"
                val out = File(dir, key + if (png) ".png" else ".jpg")
                FileOutputStream(out).use { o ->
                    bmp.compress(if (png) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG, 88, o)
                }
                bmp.recycle()
                prune()
                return file(out, if (png) "image/png" else "image/jpeg", "miss", 0, cacheable = true)
            } finally {
                raw.delete()
            }
        }
    }

    /** Keep the image cache under ~250 MB, dropping least recently used files. */
    private fun prune() {
        val files = dir.listFiles { f -> f.name.endsWith(".jpg") || f.name.endsWith(".png") } ?: return
        var total = files.sumOf { it.length() }
        val max = 250L shl 20
        if (total <= max) return
        files.sortedBy { it.lastModified() }.forEach { f ->
            if (total > max * 8 / 10) { total -= f.length(); f.delete() }
        }
    }

    // ---- helpers ----------------------------------------------------------------

    private fun open(u: URL, accept: String): HttpURLConnection {
        val c = u.openConnection() as HttpURLConnection
        c.connectTimeout = 8000
        c.readTimeout = 20000
        c.instanceFollowRedirects = true
        c.setRequestProperty("User-Agent", "FlightDay/${BuildConfig.VERSION_NAME} (Android dashboard)")
        c.setRequestProperty("Accept", accept)
        return c
    }

    private fun copyLimited(i: InputStream, o: FileOutputStream, max: Long) {
        val buf = ByteArray(64 * 1024)
        var total = 0L
        while (true) {
            val n = i.read(buf)
            if (n < 0) break
            total += n
            if (total > max) throw IllegalStateException("response too large")
            o.write(buf, 0, n)
        }
    }

    private fun file(f: File, mime: String, cache: String, ageSec: Long, cacheable: Boolean = false): WebResourceResponse {
        val headers = mapOf(
            "X-OW-Cache" to cache,
            "X-OW-Age" to ageSec.toString(),
            "Access-Control-Expose-Headers" to "X-OW-Cache, X-OW-Age",
            "Cache-Control" to if (cacheable) "max-age=604800" else "no-store",
        )
        return WebResourceResponse(mime, if (mime.startsWith("image/")) null else "utf-8", 200, "OK", headers, FileInputStream(f))
    }

    private fun error(code: Int, reason: String) = WebResourceResponse(
        "text/plain", "utf-8", code, reason, mapOf("Cache-Control" to "no-store"),
        ByteArrayInputStream(reason.toByteArray()),
    )

    private fun lock(key: String): Any = locks.getOrPut(key) { Any() }

    private fun sha1(s: String): String =
        MessageDigest.getInstance("SHA-1").digest(s.toByteArray()).joinToString("") { "%02x".format(it) }
}
