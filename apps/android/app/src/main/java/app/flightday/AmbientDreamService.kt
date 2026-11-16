package app.flightday

import android.service.dreams.DreamService
import android.webkit.WebView

/**
 * Android screensaver ("Daydream"): the dashboard's ambient view — living
 * background, clock, next event / launch countdown — driven by the same
 * web bundle and background engine as the dashboard (index.html?mode=dream).
 *
 */
class AmbientDreamService : DreamService() {
    private var web: WebView? = null

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        isInteractive = false   // any key / touch ends the dream
        isFullscreen = true
        isScreenBright = true
        val w = WallWeb.create(this, null) { finish() }   // renderer died: leave the screensaver, back to Home
        web = w
        setContentView(w)
        w.loadUrl(WallWeb.url("dream"))
    }

    override fun onDreamingStarted() {
        super.onDreamingStarted()
        web?.onResume()
        web?.resumeTimers()
        WallWeb.event(web,"resume")
    }

    override fun onDreamingStopped() {
        WallWeb.event(web,"pause")
        web?.onPause()
        super.onDreamingStopped()
    }

    override fun onDetachedFromWindow() {
        web?.let { it.loadUrl("about:blank"); it.destroy() }
        web = null
        super.onDetachedFromWindow()
    }
}
