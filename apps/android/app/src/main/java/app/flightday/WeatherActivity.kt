package app.flightday

import android.annotation.SuppressLint
import android.app.Activity
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView

/** Fullscreen public browser surface. Deliberately separate from WallWeb and its privileged bridge. */
class WeatherActivity : Activity() {
    companion object {
        fun isAppleAttribution(url: String): Boolean = runCatching {
            val u = android.net.Uri.parse(url)
            u.scheme == "https" && u.host == "weatherkit.apple.com" && u.path == "/legal-attribution.html" &&
                u.userInfo == null && u.port == -1
        }.getOrDefault(false)
    }
    private var browser: WebView? = null

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val url = intent.getStringExtra("url")?.takeIf { AccuWeather.destination(it) != null || isAppleAttribution(it) } ?: AccuWeather.HOME
        val pageTitle = if (isAppleAttribution(url)) "Apple Weather" else "AccuWeather"
        val density = resources.displayMetrics.density
        fun dp(value: Int) = (value * density).toInt()
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.rgb(14, 14, 20))
        }
        val bar = LinearLayout(this).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(16), dp(6), dp(16), dp(6))
        }
        val title = TextView(this).apply { text = pageTitle; textSize = 20f; gravity = Gravity.CENTER_VERTICAL; setTextColor(Color.WHITE) }
        val close = Button(this).apply {
            text = "Close"; textSize = 20f; contentDescription = "Close $pageTitle and return to dashboard"
            setOnClickListener { finish() }
        }
        bar.addView(title, LinearLayout.LayoutParams(0, dp(52), 1f))
        bar.addView(close, LinearLayout.LayoutParams(dp(140), dp(52)))
        root.addView(bar)
        val status = TextView(this).apply {
            text = "Loading $pageTitle…"; textSize = 18f; setTextColor(Color.WHITE)
            setPadding(dp(16), dp(8), dp(16), dp(8))
        }
        root.addView(status)
        val page = WebView(this)
        browser = page
        page.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            useWideViewPort = true
            loadWithOverviewMode = true
            builtInZoomControls = true
            displayZoomControls = false
            allowFileAccess = false
            allowContentAccess = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            mediaPlaybackRequiresUserGesture = true
            setGeolocationEnabled(false)
        }
        page.webViewClient = object : WebViewClient() {
            // Keep HTTPS browsing inside this surface. Never launch intent/market/download handlers.
            override fun shouldInterceptRequest(view: WebView, request: android.webkit.WebResourceRequest): android.webkit.WebResourceResponse? =
                if(request.url.scheme=="http") android.webkit.WebResourceResponse("text/plain","utf-8",403,"Forbidden",emptyMap(),java.io.ByteArrayInputStream(byteArrayOf())) else null
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
                request.url.scheme != "https"
            override fun onPageStarted(view: WebView, url: String?, favicon: android.graphics.Bitmap?) {
                status.text = "Loading $pageTitle…"; status.visibility = View.VISIBLE
            }
            override fun onPageFinished(view: WebView, url: String?) {
                if (status.text == "Loading $pageTitle…") status.visibility = View.GONE
            }
            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (request.isForMainFrame) {
                    status.text = "Unable to load $pageTitle. Check your connection, or Close to return to the dashboard."
                    status.visibility = View.VISIBLE
                }
            }
            override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) {
                if (request.isForMainFrame) {
                    status.text = "$pageTitle is unavailable (HTTP ${response.statusCode}). Close to return to the dashboard."
                    status.visibility = View.VISIBLE
                }
            }
            override fun onRenderProcessGone(view: WebView, detail: android.webkit.RenderProcessGoneDetail): Boolean {
                (view.parent as? android.view.ViewGroup)?.removeView(view)
                view.destroy(); browser = null
                status.text = "$pageTitle closed unexpectedly. Close to return to the dashboard."
                status.visibility = View.VISIBLE
                return true
            }
        }
        page.webChromeClient = WebChromeClient()
        page.setDownloadListener { _, _, _, _, _ ->
            status.text = "Downloads are unavailable here. Close to return to the dashboard."
            status.visibility = View.VISIBLE
        }
        root.addView(page, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
        setContentView(root)
        immersive()
        close.requestFocus() // D-pad Back and an immediately reachable native Close always work.
        if (savedInstanceState == null || page.restoreState(savedInstanceState) == null) page.loadUrl(url)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        browser?.saveState(outState)
        super.onSaveInstanceState(outState)
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.keyCode == KeyEvent.KEYCODE_BACK) {
            if (event.action == KeyEvent.ACTION_UP) finish()
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) immersive()
    }

    @Suppress("DEPRECATION")
    private fun immersive() {
        if (Build.VERSION.SDK_INT >= 30) {
            window.setDecorFitsSystemWindows(false)
            window.insetsController?.let {
                it.hide(WindowInsets.Type.systemBars())
                it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            }
        } else window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or
            View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
            View.SYSTEM_UI_FLAG_LAYOUT_STABLE or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
            View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
    }

    override fun onPause() { browser?.onPause(); super.onPause() }
    override fun onResume() { super.onResume(); browser?.onResume() }
    override fun onDestroy() {
        browser?.let { (it.parent as? android.view.ViewGroup)?.removeView(it); it.stopLoading(); it.destroy() }
        browser = null
        super.onDestroy()
    }
}
