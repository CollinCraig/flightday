package app.flightday

import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Color
import android.net.Uri
import android.util.Log
import android.webkit.ConsoleMessage
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.WebViewAssetLoader

/** Shared WebView setup for the dashboard activity and the screensaver. */
object WallWeb {
    const val TAG = "FlightDay"
    const val HOST = "appassets.androidplatform.net"
    private const val INDEX = "https://$HOST/assets/web/index.html"

    fun isTv(ctx: Context): Boolean =
        ctx.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)

    /** mode = "panel" | "tv" | "dream" */
    fun url(mode: String, extra: String = ""): String = "$INDEX?mode=$mode$extra"

    @SuppressLint("SetJavaScriptEnabled")
    fun create(ctx: Context, bridge: Any?, onRendererGone: (() -> Unit)? = null): WebView {
        val web = WebView(ctx)
        web.setBackgroundColor(Color.BLACK)
        web.overScrollMode = WebView.OVER_SCROLL_NEVER
        web.isVerticalScrollBarEnabled = false
        web.isHorizontalScrollBarEnabled = false
        web.isHapticFeedbackEnabled = false
        web.isLongClickable = false
        web.setOnLongClickListener { true } // no text-selection popups on a wall panel

        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            databaseEnabled = true
            mediaPlaybackRequiresUserGesture = false
            textZoom = 100
            minimumFontSize = 1
            minimumLogicalFontSize = 1
            useWideViewPort = true
            loadWithOverviewMode = false
            setSupportZoom(false)
            builtInZoomControls = false
            displayZoomControls = false
            allowFileAccess = false
            allowContentAccess = false
            cacheMode = WebSettings.LOAD_DEFAULT
            // All page code is bundled; a LAN Home Assistant is usually plain http/ws.
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
        }

        val assets = WebViewAssetLoader.Builder()
            .setDomain(HOST)
            .addPathHandler("/assets/", WebViewAssetLoader.AssetsPathHandler(ctx))
            .build()
        val proxy = NetProxy(ctx.applicationContext)

        web.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                val u = request.url
                if(u.scheme == "http") {
                    if(!HaUrlPolicy.permitsConfiguredOrigin(u.toString()) || request.method!="GET") return denied()
                    return try {
                        val c=java.net.URL(u.toString()).openConnection() as java.net.HttpURLConnection
                        c.instanceFollowRedirects=false;c.connectTimeout=8000;c.readTimeout=15000
                        request.requestHeaders.forEach { (k,v)->c.setRequestProperty(k,v) }
                        if(c.responseCode in 300..399) { c.disconnect();denied() }
                        else WebResourceResponse(c.contentType?.substringBefore(';')?:"application/octet-stream",null,c.responseCode,c.responseMessage?:"Response",mapOf("Access-Control-Allow-Origin" to "https://$HOST"),if(c.responseCode<400)c.inputStream else c.errorStream)
                    } catch (_:Exception) {denied()}
                }
                if (u.host == HOST && u.path?.startsWith("/net/") == true) return proxy.handle(u)
                return assets.shouldInterceptRequest(u)
            }

            // The WebView renderer died (out of memory, a Chromium crash). Returning true keeps the app alive;
            // the owner replaces this view (activity) or leaves cleanly (screensaver).
            override fun onRenderProcessGone(view: WebView, detail: android.webkit.RenderProcessGoneDetail): Boolean {
                Log.w(TAG, "WebView renderer gone (crashed=${detail.didCrash()})")
                web.post { onRendererGone?.invoke() }
                return true
            }

            // The dashboard never navigates anywhere.
            // the dashboard page itself never navigates away; embedded players (webcasts) may load in frames
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
                (request.url.scheme == "http" && !HaUrlPolicy.permitsConfiguredOrigin(request.url.toString())) || request.isForMainFrame && request.url.host != HOST
        }
        web.webChromeClient = object : WebChromeClient() {
            // WebView's stock poster is a large grey play glyph; a connecting stream shows nothing instead
            override fun getDefaultVideoPoster(): android.graphics.Bitmap =
                android.graphics.Bitmap.createBitmap(1, 1, android.graphics.Bitmap.Config.ARGB_8888)
            override fun onConsoleMessage(m: ConsoleMessage): Boolean {
                // Public pages never forward console content to Android logs.
                return true
            }
        }
        if (bridge != null) web.addJavascriptInterface(bridge, "OmarchyNative")
        app.flightday.bridge.WallpaperPower(web).attach()
        return web
    }

    fun js(web: WebView?, code: String) {
        web?.post { web.evaluateJavascript(code, null) }
    }

    /** Tell the page about a native event: OW.native(name, payload). */
    fun event(web: WebView?, name: String, payloadJson: String = "null") {
        js(web, "window.OW&&OW.native&&OW.native('$name',$payloadJson)")
    }

    private fun denied() = WebResourceResponse("text/plain","utf-8",403,"Forbidden",emptyMap(),java.io.ByteArrayInputStream(HaUrlPolicy.MESSAGE.toByteArray()))

    fun uri(s: String): Uri = Uri.parse(s)
}
